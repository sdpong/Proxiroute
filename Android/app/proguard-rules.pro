# The probe keeps its model by name, so the rules of nothing are stripped.
# Nothing here is obfuscated in the debug build; the release build of the
# probe is not something that is published.
-keepclassmembers class com.sdpong.proxiroute.probe.** {
    *;
}
