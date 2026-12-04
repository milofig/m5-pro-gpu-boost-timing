#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern CFMutableDictionaryRef IOReportCopyAllChannels(uint64_t, uint64_t);
extern CFTypeRef IOReportCreateSubscription(CFTypeRef, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(CFTypeRef, CFMutableDictionaryRef, CFTypeRef);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
extern int32_t IOReportStateGetCount(CFDictionaryRef);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef, int32_t);
extern int64_t IOReportStateGetResidency(CFDictionaryRef, int32_t);

enum { maxStates = 32, maxSamples = 2048, inFlight = 3 };
typedef struct { uint64_t before, after; int64_t ticks[maxStates]; } Sample;
typedef struct {
    CFTypeRef subscription;
    CFMutableDictionaryRef channels;
    int states;
    char names[maxStates][48];
    Sample samples[maxSamples];
    size_t count;
    atomic_bool ready, idleReady, stop;
    bool failed;
    uint64_t period;
} Trace;

static double nanosecondsPerTick;

static double hostSeconds(uint64_t ticks) {
    return (double)ticks * nanosecondsPerTick / 1e9;
}

static bool sample(Trace *trace, Sample *out) {
    out->before = mach_absolute_time();
    CFDictionaryRef snapshot = IOReportCreateSamples(trace->subscription,trace->channels,NULL);
    out->after = mach_absolute_time();
    if (!snapshot) return false;
    CFArrayRef channels = CFDictionaryGetValue(snapshot,CFSTR("IOReportChannels"));
    if (!channels || CFArrayGetCount(channels) != 1) {
        CFRelease(snapshot);
        return false;
    }
    CFDictionaryRef row = CFArrayGetValueAtIndex(channels,0);
    bool valid = true;
    for (int i = 0; i < trace->states; ++i) {
        out->ticks[i] = IOReportStateGetResidency(row,i);
        valid &= out->ticks[i] >= 0;
    }
    CFRelease(snapshot);
    return valid;
}

static bool setup(Trace *trace) {
    CFMutableDictionaryRef group = IOReportCopyAllChannels(0,0);
    if (!group) return false;
    CFArrayRef items = CFDictionaryGetValue(group,CFSTR("IOReportChannels"));
    CFDictionaryRef channel = NULL;
    for (CFIndex i = 0; items && i < CFArrayGetCount(items); ++i) {
        CFDictionaryRef row = CFArrayGetValueAtIndex(items,i);
        CFStringRef name = IOReportChannelGetChannelName(row);
        if (name && CFEqual(name,CFSTR("GPUPH"))) { channel = row; break; }
    }
    bool valid = false;
    if (channel) {
        trace->states = IOReportStateGetCount(channel);
        valid = trace->states > 0 && trace->states <= maxStates;
        const void *only[] = {channel};
        CFArrayRef selected = CFArrayCreate(NULL,only,1,&kCFTypeArrayCallBacks);
        CFDictionarySetValue(group,CFSTR("IOReportChannels"),selected);
        CFRelease(selected);
        if (valid) trace->subscription = IOReportCreateSubscription(NULL,group,&trace->channels,0,NULL);
    }
    CFRelease(group);
    if (!valid || !trace->subscription || !trace->channels) return false;
    CFDictionaryRef snapshot = IOReportCreateSamples(trace->subscription,trace->channels,NULL);
    if (!snapshot) return false;
    CFArrayRef rows = CFDictionaryGetValue(snapshot,CFSTR("IOReportChannels"));
    valid = rows && CFArrayGetCount(rows) == 1;
    if (valid) {
        CFDictionaryRef row = CFArrayGetValueAtIndex(rows,0);
        for (int i = 0; valid && i < trace->states; ++i) {
            CFStringRef name = IOReportStateGetNameForIndex(row,i);
            valid = name && CFStringGetCString(name,trace->names[i],sizeof(trace->names[i]),kCFStringEncodingUTF8);
        }
    }
    CFRelease(snapshot);
    return valid && strcmp(trace->names[0],"OFF") == 0;
}

static void *collect(void *context) {
    Trace *trace = context;
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
    uint64_t next = mach_absolute_time();
    uint64_t idleStart = 0;
    do {
        if (!sample(trace,&trace->samples[trace->count])) {
            trace->failed = true;
            atomic_store(&trace->ready,true);
            break;
        }
        if (trace->count > 0) {
            Sample *current = &trace->samples[trace->count];
            Sample *previous = current - 1;
            bool active = false;
            for (int state = 1; state < trace->states; ++state) {
                active |= current->ticks[state] != previous->ticks[state];
            }
            if (active) idleStart = 0;
            else if (idleStart == 0 && current->ticks[0] > previous->ticks[0]) idleStart = previous->after;
            atomic_store(&trace->idleReady,idleStart > 0 && hostSeconds(current->after-idleStart) >= .004);
        }
        ++trace->count;
        atomic_store(&trace->ready,true);
        next += trace->period;
        uint64_t now = mach_absolute_time();
        if (next <= now) next = now + trace->period;
        mach_wait_until(next);
    } while (trace->count < maxSamples && !atomic_load(&trace->stop));
    return NULL;
}

static NSString * const shader =
    @"#include <metal_stdlib>\n"
    @"using namespace metal;\n"
    @"kernel void load(device float4 *out [[buffer(0)]], constant uint &seed [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
    @"  float4 x = float4(i & 1023, i & 511, i & 255, i & 127) * 0.0009 + float(seed & 15)*0.002;\n"
    @"  float4 y = x.wxyz + float4(0.031,0.057,0.079,0.091);\n"
    @"  for (uint j = 0; j < 144; ++j) {\n"
    @"    x = fma(x, 0.9961, y * 0.0024);\n"
    @"    y = fma(y, 0.9973, x.yzwx * 0.0017);\n"
    @"  }\n"
    @"  out[i] = x+y;\n"
    @"}\n";

static id<MTLCommandBuffer> enqueue(id<MTLCommandQueue> queue, id<MTLComputePipelineState> pipeline,
                                    id<MTLBuffer> buffer, uint32_t seed, NSUInteger threads) {
    id<MTLCommandBuffer> command = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:buffer offset:0 atIndex:0];
    [encoder setBytes:&seed length:sizeof(seed) atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(threads,1,1) threadsPerThreadgroup:MTLSizeMake(128,1,1)];
    [encoder endEncoding];
    return command;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        int rounds = argc > 1 ? atoi(argv[1]) : 24;
        int sampleUs = argc > 2 ? atoi(argv[2]) : 350;
        int idleMs = argc > 3 ? atoi(argv[3]) : 1000;
        int gpuThreads = argc > 4 ? atoi(argv[4]) : 131072;
        bool pulse = argc > 5 && strcmp(argv[5],"pulse") == 0;
        if (argc > 6 || (argc > 5 && !pulse && strcmp(argv[5],"stream") != 0) ||
            rounds < 1 || rounds > 100 || sampleUs < 100 || sampleUs > 4000 ||
            idleMs < 100 || idleMs > 4000 || gpuThreads < 8192 || gpuThreads > 1048576) {
            fputs("Usage: boost [rounds 1-100] [sample_us 100-4000] [idle_ms 100-4000] [gpu_threads 8192-1048576] [stream|pulse]\n",stderr);
            return 1;
        }
        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        nanosecondsPerTick = (double)timebase.numer/timebase.denom;
        static Trace trace;
        trace.period = (uint64_t)(sampleUs*1000 / nanosecondsPerTick);
        if (!setup(&trace)) { fputs("GPUPH residency unavailable on this Mac.\n",stderr); return 1; }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:shader options:nil error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"load"];
        id<MTLComputePipelineState> pipeline = function ?
            [device newComputePipelineStateWithFunction:function error:&error] : nil;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> buffers[inFlight];
        for (int i = 0; i < inFlight; ++i) {
            buffers[i] = [device newBufferWithLength:gpuThreads*16 options:MTLResourceStorageModePrivate];
        }
        if (!pipeline || !queue || !buffers[0] || !buffers[1] || !buffers[2]) {
            fprintf(stderr,"Metal setup failed: %s\n",error.localizedDescription.UTF8String ?: "allocation");
            return 1;
        }
        id<MTLCommandBuffer> warmup = enqueue(queue,pipeline,buffers[0],0,gpuThreads);
        [warmup commit]; [warmup waitUntilCompleted];
        if (warmup.status != MTLCommandBufferStatusCompleted) return 1;
        fprintf(stderr,"%s, %d trials, requested %d us sampling, %d ms minimum idle, %d GPU threads, %s\n",
                device.name.UTF8String,rounds,sampleUs,idleMs,gpuThreads,pulse ? "pulse" : "stream");

        puts("trial,sample,commit_s,gpu_start_s,first_gpu_end_s,last_gpu_end_s,read_start_s,read_end_s,state,ticks");
        for (int trial = 1; trial <= rounds; ++trial) {
            @autoreleasepool {
                uint64_t idle = 1000u * (idleMs + (trial * 73) % 199);
                mach_wait_until(mach_absolute_time() + (uint64_t)(idle*1000 / nanosecondsPerTick));
                id<MTLCommandBuffer> commands[inFlight];
                int queued = pulse ? 1 : inFlight;
                for (int i = 0; i < queued; ++i) {
                    commands[i] = enqueue(queue,pipeline,buffers[i],i,gpuThreads);
                }
                trace.count = 0;
                trace.failed = false;
                atomic_store(&trace.stop,false);
                atomic_store(&trace.ready,false);
                atomic_store(&trace.idleReady,false);
                pthread_t sampler;
                if (pthread_create(&sampler,NULL,collect,&trace)) return 1;
                while (!atomic_load(&trace.ready)) usleep(100);
                usleep(12000);
                double idleDeadline = hostSeconds(mach_absolute_time()) + .30;
                while (!atomic_load(&trace.idleReady) && hostSeconds(mach_absolute_time()) < idleDeadline) usleep(100);

                double commit = hostSeconds(mach_absolute_time());
                for (int i = 0; i < queued; ++i) [commands[i] commit];

                double begin = 0, firstEnd = 0, lastEnd = 0;
                unsigned index = 0;
                for (;; ++index) {
                    @autoreleasepool {
                        int slot = index % inFlight;
                        id<MTLCommandBuffer> command = commands[slot];
                        [command waitUntilCompleted];
                        if (command.status != MTLCommandBufferStatusCompleted) break;
                        if (index == 0) {
                            begin = command.GPUStartTime;
                            firstEnd = command.GPUEndTime;
                        }
                        lastEnd = command.GPUEndTime;
                        if (pulse) break;
                        if (lastEnd >= begin + .080) {
                            for (int i = 1; i < inFlight; ++i) {
                                id<MTLCommandBuffer> trailing = commands[(slot+i)%inFlight];
                                [trailing waitUntilCompleted];
                                lastEnd = fmax(lastEnd,trailing.GPUEndTime);
                            }
                            break;
                        }
                        commands[slot] = enqueue(queue,pipeline,buffers[slot],index+inFlight,gpuThreads);
                        [commands[slot] commit];
                    }
                }
                usleep(pulse ? 15000 : 4000);
                atomic_store(&trace.stop,true);
                pthread_join(sampler,NULL);
                if (trace.failed || trace.count < 2 || !(begin >= commit && firstEnd > begin && (pulse || lastEnd-begin >= .080))) {
                    fputs("Invalid Metal timestamps or residency samples.\n",stderr);
                    return 1;
                }
                for (size_t i = 0; i < trace.count; ++i) {
                    const Sample *s = &trace.samples[i];
                    for (int state = 0; state < trace.states; ++state) {
                        printf("%d,%zu,%.9f,%.9f,%.9f,%.9f,%.9f,%.9f,%s,%lld\n",
                               trial,i,0.0,begin-commit,firstEnd-commit,lastEnd-commit,
                               hostSeconds(s->before)-commit,hostSeconds(s->after)-commit,trace.names[state],s->ticks[state]);
                    }
                }
                fflush(stdout);
            }
        }
        CFRelease(trace.channels);
        CFRelease(trace.subscription);
    }
    return 0;
}
