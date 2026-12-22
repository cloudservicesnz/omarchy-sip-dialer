#ifndef OMARCHY_BLF_DIALOG_INFO_H
#define OMARCHY_BLF_DIALOG_INFO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define DIALOG_INFO_MAX_XML_BYTES 65536
#define DIALOG_INFO_MAX_DIALOGS   64
#define DIALOG_INFO_MAX_ID_LEN    128

enum blf_state {
    BLF_STATE_UNKNOWN = 0,
    BLF_STATE_FREE,
    BLF_STATE_RINGING,
    BLF_STATE_BUSY
};

enum dialog_info_result {
    DIALOG_INFO_OK = 0,
    DIALOG_INFO_IGNORED,
    DIALOG_INFO_RESUBSCRIBE,
    DIALOG_INFO_ERR
};

enum dialog_item_state {
    DIALOG_ITEM_PENDING = 0,
    DIALOG_ITEM_EARLY,
    DIALOG_ITEM_CONFIRMED,
    DIALOG_ITEM_TERMINATED
};

struct dialog_item {
    char id[DIALOG_INFO_MAX_ID_LEN];
    enum dialog_item_state state;
};

struct dialog_info_tracker {
    char extension[32];
    char tenant[256];
    bool has_version;
    uint64_t last_version;
    enum blf_state state;
    size_t dialog_count;
    struct dialog_item dialogs[DIALOG_INFO_MAX_DIALOGS];
};

void dialog_info_init(struct dialog_info_tracker *tracker,
                      const char *extension,
                      const char *tenant);

void dialog_info_reset(struct dialog_info_tracker *tracker);

const char *blf_state_name(enum blf_state state);

enum dialog_info_result dialog_info_apply(struct dialog_info_tracker *tracker,
                                          const char *xml,
                                          size_t len);

#endif /* OMARCHY_BLF_DIALOG_INFO_H */
