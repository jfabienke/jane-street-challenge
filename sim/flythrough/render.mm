// Load the trace shader at runtime. No Xcode project or offline metal compiler.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <cstdio>

static id<MTLDevice> gpu;
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> cast, finish;
static id<MTLBuffer> carrier, chip, rgb;
static id<MTLTexture> masks, signals, hdr;
static int W, H;
static id<MTLTexture> tex(MTLPixelFormat fmt, int w, int h, bool mip) {
    auto t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:mip];
    t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    t.storageMode = MTLStorageModeShared;
    return [gpu newTextureWithDescriptor:t];
}
static void fill(id<MTLTexture> t, const void *bytes) {
    [t replaceRegion:MTLRegionMake2D(0, 0, t.width, t.height)
         mipmapLevel:0
           withBytes:bytes
         bytesPerRow:t.width * 4];
}
static void mips(id<MTLCommandBuffer> cb, id<MTLTexture> t) {
    auto b = [cb blitCommandEncoder];
    [b generateMipmapsForTexture:t];
    [b endEncoding];
}
extern "C" int prepare(const char *shader, const char *folder, int w, int h) {
    @autoreleasepool {
        gpu = MTLCreateSystemDefaultDevice();
        if (!gpu) {
            fprintf(stderr, "Metal device unavailable\n");
            return 1;
        }
        W = w;
        H = h;
        NSError *err = nil;
        NSString *source = [NSString stringWithContentsOfFile:@(shader)
                                                     encoding:NSUTF8StringEncoding
                                                        error:&err];
        auto lib = [gpu newLibraryWithSource:source options:nil error:&err];
        if (!lib) {
            NSLog(@"%@", err);
            return 1;
        }
        cast = [gpu newComputePipelineStateWithFunction:[lib newFunctionWithName:@"raytrace"] error:&err];
        finish = [gpu newComputePipelineStateWithFunction:[lib newFunctionWithName:@"grade"] error:&err];
        if (!cast || !finish) {
            NSLog(@"%@", err);
            return 1;
        }
        auto data = ^NSData *(NSString *name) {
          return [NSData dataWithContentsOfFile:[@(folder) stringByAppendingPathComponent:name]
                                        options:NSDataReadingMappedIfSafe
                                          error:nil];
        };
        auto geom = ^id<MTLBuffer>(NSString *name) {
            NSData *bytes = data(name);
            return [gpu newBufferWithBytes:bytes.bytes
                                    length:bytes.length
                                   options:MTLResourceStorageModeShared];
        };
        chip = geom(@"micro.bin");
        carrier = geom(@"carrier.bin");
        queue = [gpu newCommandQueue];
        rgb = [gpu newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
        hdr = tex(MTLPixelFormatRGBA16Float, W, H, false);
        masks = tex(MTLPixelFormatRGBA8Unorm, 8192, 7168, true);
        signals = tex(MTLPixelFormatRGBA8Unorm, 2048, 1792, true);
        NSData *image = data(@"chip.bin");
        if (image.length != 8192 * 7168 * 4 || !carrier || !chip)
            return 2;
        fill(masks, image.bytes);
        auto cb = [queue commandBuffer];
        mips(cb, masks);
        [cb commit];
        [cb waitUntilCompleted];
        return 0;
    }
}
extern "C" int render(const float *frame, const void *routes, void *output) {
    @autoreleasepool {
        auto cb = [queue commandBuffer];
        if (routes) {
            fill(signals, routes);
            mips(cb, signals);
        }
        for (int pass = 0; pass < 2; pass++) {
            auto enc = [cb computeCommandEncoder];
            [enc setComputePipelineState:pass ? finish : cast];
            [enc setBuffer:carrier offset:0 atIndex:0];
            [enc setBuffer:chip offset:0 atIndex:1];
            [enc setBuffer:rgb offset:0 atIndex:2];
            [enc setBytes:frame length:24 * sizeof(float) atIndex:3];
            [enc setTexture:masks atIndex:0];
            [enc setTexture:signals atIndex:1];
            [enc setTexture:hdr atIndex:2];
            [enc dispatchThreads:MTLSizeMake(W, H, 1) threadsPerThreadgroup:MTLSizeMake(16, 8, 1)];
            [enc endEncoding];
        }
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error) {
            NSLog(@"%@", cb.error);
            return 1;
        }
        memcpy(output, rgb.contents, W * H * 4);
        return 0;
    }
}
