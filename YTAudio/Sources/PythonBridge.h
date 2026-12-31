#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Starts the embedded Python runtime (once) and runs ytbridge.download.
/// Blocks the calling thread: call from a background queue.
@interface PythonBridge : NSObject
+ (nullable NSString *)downloadURL:(NSString *)url
                         outputDir:(NSString *)dir
                          progress:(void (^)(double fraction, NSString *message))progress
                             error:(NSString * _Nullable * _Nullable)error;
/// Downloads a whole playlist. Returns JSON {"title","files":[...],"failed":[...]}. Blocks.
+ (nullable NSString *)downloadPlaylistURL:(NSString *)url
                                 outputDir:(NSString *)dir
                                  progress:(void (^)(double fraction, NSString *message))progress
                                     error:(NSString * _Nullable * _Nullable)error;
/// Searches YouTube. Returns a JSON array string. Blocks: call from a background queue.
+ (nullable NSString *)searchQuery:(NSString *)query
                             error:(NSString * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
