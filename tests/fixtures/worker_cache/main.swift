
import CacheNative

#if DEBUG
let configuration = "debug"
#else
let configuration = "release"
#endif
#if ALTERNATE
let variant = "alternate"
#else
let variant = "ordinary"
#endif

print(configuration, variant, swiftValue, CACHE_NATIVE_VALUE)
