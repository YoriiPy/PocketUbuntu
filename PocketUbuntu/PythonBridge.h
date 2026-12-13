#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Настоящий CPython 3.13, встроенный в приложение (BeeWare Python-Apple-support).
@interface PocketPython : NSObject
/// Выполняет код, возвращает объединённый stdout+stderr.
/// cwd — виртуальный путь внутри песочницы, уже переведённый в реальный.
+ (NSString *)runCode:(NSString *)code
                  cwd:(NSString *)cwd
                 argv:(NSArray<NSString *> *)argv
             exitCode:(int *)exitCode;
+ (BOOL)isAvailable;
+ (NSString *)version;
@end

NS_ASSUME_NONNULL_END
