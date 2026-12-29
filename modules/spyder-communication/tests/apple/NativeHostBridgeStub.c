/* Test-only ABI double. No network, cryptography or production linkage. */
#include "spyder_communication.h"
#include <stdlib.h>
#include <string.h>
struct SpyderNativeHost {
    SpyderCheckpointPersist persist;
    void *context;
    SpyderRevisionChanged changed;
    void *events;
    uint64_t revision;
};
SpyderNativeHost *spyder_comm_host_open_v1(const uint8_t *config,size_t length,const uint8_t *storage_key,const uint8_t *transport,size_t transport_length,SpyderCheckpointPersist persist,void *context){
    if (!config || !length || !storage_key || !transport || !transport_length || !persist) return NULL;
    SpyderNativeHost *h=calloc(1, sizeof *h); if(h){h->persist=persist;h->context=context;} return h;
}
SpyderNativeHost *spyder_comm_host_open_with_events_v1(
    const uint8_t *config, size_t length, const uint8_t *storage_key,
    const uint8_t *transport, size_t transport_length,
    SpyderCheckpointPersist persist, void *context,
    SpyderRevisionChanged changed, void *event_context) {
    if (!changed || !event_context) return NULL;
    SpyderNativeHost *h = spyder_comm_host_open_v1(config, length, storage_key, transport,
                                                  transport_length, persist, context);
    if (h) { h->changed = changed; h->events = event_context; }
    return h;
}
ptrdiff_t spyder_comm_host_command_v1(SpyderNativeHost *h,const uint8_t *input,size_t length,uint8_t *out,size_t capacity){
    if(!h||!input||!length||!out||capacity!=4194304) return -1;
    const char *s="{\"ok\":true,\"value\":1}";
    if (input[0] == 'b' && h->changed) {
        for (int i = 0; i < 10000; i++) h->changed(h->events, ++h->revision);
    }
    if(input[0]=='r') s="{\"ok\":false}";
    if(input[0]=='m') s="not json";
    if(input[0]=='c') { const uint8_t cp[]={1,2,3}; if(h->persist(h->context,cp,sizeof cp)!=1) s="{\"ok\":false}"; }
    memcpy(out,s,strlen(s));return (ptrdiff_t)strlen(s);
}
void spyder_comm_host_close_v1(SpyderNativeHost *h){
    if (h && h->changed) h->changed(h->events, ++h->revision);
    free(h);
}
