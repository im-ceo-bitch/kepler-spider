// A signed Release without the native Rust host is a non-functional Messenger.
// Debug/candidate and unit tests may still compile without the provider.
#if os(iOS) && !DEBUG && !SPYDER_MESSENGER_V2
#error("Spider Messenger Release requires the native SPYDER_MESSENGER_V2 engine. Use the updated TestFlight workflow.")
#endif
