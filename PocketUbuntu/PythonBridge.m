#import "PythonBridge.h"
#import <Python/Python.h>

static BOOL pocketPythonStarted = NO;
static NSLock *pocketPythonLock = nil;

@implementation PocketPython

+ (void)initialize {
    if (self == [PocketPython class]) {
        pocketPythonLock = [[NSLock alloc] init];
    }
}

+ (NSString *)stdlibPath {
    NSString *resource = [[NSBundle mainBundle] resourcePath];
    return [resource stringByAppendingPathComponent:@"python-stdlib"];
}

+ (BOOL)isAvailable {
    return [[NSFileManager defaultManager] fileExistsAtPath:
        [[self stdlibPath] stringByAppendingPathComponent:@"encodings/__init__.py"]];
}

+ (NSString *)version {
    return [NSString stringWithUTF8String:Py_GetVersion()];
}

+ (BOOL)startIfNeeded {
    if (pocketPythonStarted) return YES;
    if (![self isAvailable]) return NO;

    PyConfig config;
    PyConfig_InitPythonConfig(&config);
    config.isolated = 0;
    config.use_environment = 0;
    config.user_site_directory = 0;
    config.site_import = 1;
    config.write_bytecode = 0;
    config.buffered_stdio = 0;

    NSString *stdlib = [self stdlibPath];
    NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *sitePackages = [[documents stringByAppendingPathComponent:@"PocketUbuntuRoot/home/ubuntu/.local/lib/python3.13/site-packages"] stringByStandardizingPath];
    [[NSFileManager defaultManager] createDirectoryAtPath:sitePackages
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    PyStatus status = PyConfig_SetString(&config, &config.home, [stdlib fileSystemRepresentation]);
    if (PyStatus_Exception(status)) {
        PyConfig_Clear(&config);
        return NO;
    }
    config.module_search_paths_set = 1;
    PyWideStringList_Append(&config.module_search_paths, [stdlib fileSystemRepresentation]);
    PyWideStringList_Append(&config.module_search_paths, [sitePackages fileSystemRepresentation]);
    NSString *libDynload = [stdlib stringByAppendingPathComponent:@"lib-dynload"];
    PyWideStringList_Append(&config.module_search_paths, [libDynload fileSystemRepresentation]);

    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) {
        return NO;
    }
    pocketPythonStarted = YES;
    return YES;
}

+ (NSString *)runCode:(NSString *)code
                  cwd:(NSString *)cwd
                 argv:(NSArray<NSString *> *)argv
             exitCode:(int *)exitCode {
    [pocketPythonLock lock];
    if (exitCode) *exitCode = 0;
    if (![self startIfNeeded]) {
        if (exitCode) *exitCode = 127;
        [pocketPythonLock unlock];
        return @"python3: CPython runtime не найден в бандле (python-stdlib отсутствует)";
    }

    PyGILState_STATE gil = PyGILState_Ensure();

    // sys.argv и рабочая папка
    NSMutableArray<NSString *> *fullArgv = [NSMutableArray arrayWithObject:@"python3"];
    [fullArgv addObjectsFromArray:argv ?: @[]];
    PyObject *sysModule = PyImport_ImportModule("sys");
    if (sysModule) {
        PyObject *argvList = PyList_New((Py_ssize_t)fullArgv.count);
        for (NSUInteger i = 0; i < fullArgv.count; i++) {
            PyList_SetItem(argvList, (Py_ssize_t)i, PyUnicode_FromString([fullArgv[i] UTF8String]));
        }
        PyObject_SetAttrString(sysModule, "argv", argvList);
        Py_DECREF(argvList);
        Py_DECREF(sysModule);
    }
    if (cwd.length > 0) {
        [[NSFileManager defaultManager] changeCurrentDirectoryPath:cwd];
        NSString *insert = [NSString stringWithFormat:
            @"import sys; sys.path.insert(0, r'''%@''') if r'''%@''' not in sys.path else None", cwd, cwd];
        PyRun_SimpleString([insert UTF8String]);
    }

    // Перехват stdout/stderr в StringIO
    const char *setup =
        "import sys, io\n"
        "_pocket_out = io.StringIO()\n"
        "_pocket_old_out, _pocket_old_err = sys.stdout, sys.stderr\n"
        "sys.stdout = _pocket_out\n"
        "sys.stderr = _pocket_out\n";
    PyRun_SimpleString(setup);

    int result = PyRun_SimpleString([code UTF8String]);
    if (result != 0 && exitCode) *exitCode = 1;

    NSString *output = @"";
    PyObject *mainModule = PyImport_AddModule("__main__");
    if (mainModule) {
        PyObject *dict = PyModule_GetDict(mainModule);
        PyObject *buffer = PyDict_GetItemString(dict, "_pocket_out");
        if (buffer) {
            PyObject *value = PyObject_CallMethod(buffer, "getvalue", NULL);
            if (value) {
                const char *utf8 = PyUnicode_AsUTF8(value);
                if (utf8) output = [NSString stringWithUTF8String:utf8];
                Py_DECREF(value);
            }
        }
    }
    PyRun_SimpleString("sys.stdout, sys.stderr = _pocket_old_out, _pocket_old_err\n");
    if (PyErr_Occurred()) PyErr_Clear();

    PyGILState_Release(gil);
    [pocketPythonLock unlock];
    return output;
}

@end
