#include "dialog_info.h"

#include <ctype.h>
#include <limits.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include <libxml/parser.h>
#include <libxml/tree.h>

static const char *const DIALOG_INFO_NS = "urn:ietf:params:xml:ns:dialog-info";

static int ascii_casecmp(const char *a, const char *b)
{
    while (*a && *b) {
        int ca = tolower((unsigned char)*a);
        int cb = tolower((unsigned char)*b);
        if (ca != cb)
            return ca - cb;
        ++a;
        ++b;
    }
    return tolower((unsigned char)*a) - tolower((unsigned char)*b);
}

static int ascii_ncasecmp(const char *a, const char *b, size_t n)
{
    for (size_t i = 0; i < n; ++i) {
        int ca = tolower((unsigned char)a[i]);
        int cb = tolower((unsigned char)b[i]);
        if (ca != cb || ca == 0)
            return ca - cb;
    }
    return 0;
}

static void copy_str(char *dst, size_t dst_size, const char *src)
{
    if (dst_size == 0)
        return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t n = strlen(src);
    if (n >= dst_size)
        n = dst_size - 1;
    memcpy(dst, src, n);
    dst[n] = '\0';
}

void dialog_info_init(struct dialog_info_tracker *tracker,
                      const char *extension,
                      const char *tenant)
{
    memset(tracker, 0, sizeof(*tracker));
    copy_str(tracker->extension, sizeof(tracker->extension), extension);
    copy_str(tracker->tenant, sizeof(tracker->tenant), tenant);
    tracker->state = BLF_STATE_UNKNOWN;
}

void dialog_info_reset(struct dialog_info_tracker *tracker)
{
    tracker->has_version = false;
    tracker->last_version = 0;
    tracker->dialog_count = 0;
    tracker->state = BLF_STATE_UNKNOWN;
}

const char *blf_state_name(enum blf_state state)
{
    switch (state) {
    case BLF_STATE_FREE:
        return "free";
    case BLF_STATE_RINGING:
        return "ringing";
    case BLF_STATE_BUSY:
        return "busy";
    case BLF_STATE_UNKNOWN:
    default:
        return "unknown";
    }
}

static bool has_dialog_ns(const xmlNode *node)
{
    return node != NULL &&
           node->type == XML_ELEMENT_NODE &&
           node->ns != NULL &&
           node->ns->href != NULL &&
           strcmp((const char *)node->ns->href, DIALOG_INFO_NS) == 0;
}

static bool parse_u64(const char *s, uint64_t *out)
{
    if (!s || !*s)
        return false;
    uint64_t val = 0;
    for (const char *p = s; *p; ++p) {
        if (*p < '0' || *p > '9')
            return false;
        unsigned digit = (unsigned)(*p - '0');
        if (val > (UINT64_MAX - digit) / 10)
            return false;
        val = val * 10 + digit;
    }
    *out = val;
    return true;
}

static bool entity_matches(const char *entity,
                           const char *expected_ext,
                           const char *expected_tenant)
{
    if (!entity || !expected_ext || !*expected_ext || !expected_tenant || !*expected_tenant)
        return false;

    const char *p = entity;
    if (ascii_ncasecmp(p, "sip:", 4) == 0) {
        p += 4;
    } else if (ascii_ncasecmp(p, "sips:", 5) == 0) {
        p += 5;
    } else {
        return false;
    }

    const char *at = strchr(p, '@');
    if (!at || at == p)
        return false;

    size_t user_len = (size_t)(at - p);
    if (strlen(expected_ext) != user_len || memcmp(p, expected_ext, user_len) != 0)
        return false;

    const char *host = at + 1;
    const char *host_end = host;
    while (*host_end && *host_end != ';' && *host_end != '?' && *host_end != ':')
        ++host_end;

    if (*host_end == ':') {
        const char *port_p = host_end + 1;
        if (!isdigit((unsigned char)*port_p))
            return false;
        while (isdigit((unsigned char)*port_p))
            ++port_p;
        if (*port_p && *port_p != ';' && *port_p != '?')
            return false;
    }

    size_t host_len = (size_t)(host_end - host);
    if (host_len == 0 || host_len != strlen(expected_tenant))
        return false;

    return ascii_ncasecmp(host, expected_tenant, host_len) == 0;
}

static bool parse_dialog_state(const char *raw, enum dialog_item_state *out)
{
    if (!raw)
        return false;
    while (*raw && isspace((unsigned char)*raw))
        ++raw;
    size_t len = strlen(raw);
    while (len > 0 && isspace((unsigned char)raw[len - 1]))
        --len;

    if (len == 9 && memcmp(raw, "confirmed", 9) == 0) {
        *out = DIALOG_ITEM_CONFIRMED;
        return true;
    }
    if (len == 5 && memcmp(raw, "early", 5) == 0) {
        *out = DIALOG_ITEM_EARLY;
        return true;
    }
    if (len == 10 && memcmp(raw, "terminated", 10) == 0) {
        *out = DIALOG_ITEM_TERMINATED;
        return true;
    }
    if ((len == 6 && memcmp(raw, "trying", 6) == 0) ||
        (len == 10 && memcmp(raw, "proceeding", 10) == 0)) {
        *out = DIALOG_ITEM_PENDING;
        return true;
    }
    return false;
}

static enum blf_state compute_aggregate_state(const struct dialog_info_tracker *tracker)
{
    bool has_early = false;
    bool has_pending = false;

    for (size_t i = 0; i < tracker->dialog_count; ++i) {
        switch (tracker->dialogs[i].state) {
        case DIALOG_ITEM_CONFIRMED:
            return BLF_STATE_BUSY;
        case DIALOG_ITEM_EARLY:
            has_early = true;
            break;
        case DIALOG_ITEM_PENDING:
            has_pending = true;
            break;
        case DIALOG_ITEM_TERMINATED:
        default:
            break;
        }
    }

    if (has_early)
        return BLF_STATE_RINGING;
    if (has_pending)
        return BLF_STATE_UNKNOWN;
    return BLF_STATE_FREE;
}

static bool doc_has_dtd(const xmlDoc *doc)
{
    if (doc->intSubset != NULL || doc->extSubset != NULL)
        return true;
    for (const xmlNode *n = doc->children; n != NULL; n = n->next) {
        if (n->type == XML_DTD_NODE || n->type == XML_ENTITY_DECL)
            return true;
    }
    return false;
}

enum dialog_info_result dialog_info_apply(struct dialog_info_tracker *tracker,
                                          const char *xml,
                                          size_t len)
{
    if (!tracker || !xml || len == 0 || len > DIALOG_INFO_MAX_XML_BYTES) {
        if (tracker)
            dialog_info_reset(tracker);
        return DIALOG_INFO_ERR;
    }

    /* Disable network access, DTD loading, and entity expansion. */
    xmlDocPtr doc = xmlReadMemory(
        xml,
        (int)len,
        "dialog-info.xml",
        NULL,
        XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING
    );
    if (!doc) {
        dialog_info_reset(tracker);
        return DIALOG_INFO_ERR;
    }

    if (doc_has_dtd(doc)) {
        xmlFreeDoc(doc);
        dialog_info_reset(tracker);
        return DIALOG_INFO_ERR;
    }

    xmlNodePtr root = xmlDocGetRootElement(doc);
    if (!has_dialog_ns(root) || strcmp((const char *)root->name, "dialog-info") != 0) {
        xmlFreeDoc(doc);
        dialog_info_reset(tracker);
        return DIALOG_INFO_ERR;
    }

    xmlChar *attr_version = xmlGetNoNsProp(root, (const xmlChar *)"version");
    xmlChar *attr_state = xmlGetNoNsProp(root, (const xmlChar *)"state");
    xmlChar *attr_entity = xmlGetNoNsProp(root, (const xmlChar *)"entity");

    uint64_t version = 0;
    bool is_full = false;
    bool valid_header =
        attr_version != NULL &&
        attr_state != NULL &&
        attr_entity != NULL &&
        parse_u64((const char *)attr_version, &version) &&
        entity_matches((const char *)attr_entity, tracker->extension, tracker->tenant);

    if (valid_header) {
        if (ascii_casecmp((const char *)attr_state, "full") == 0) {
            is_full = true;
        } else if (ascii_casecmp((const char *)attr_state, "partial") == 0) {
            is_full = false;
        } else {
            valid_header = false;
        }
    }

    xmlFree(attr_version);
    xmlFree(attr_state);
    xmlFree(attr_entity);

    if (!valid_header) {
        xmlFreeDoc(doc);
        dialog_info_reset(tracker);
        return DIALOG_INFO_ERR;
    }

    if (is_full) {
        if (tracker->has_version && version < tracker->last_version) {
            xmlFreeDoc(doc);
            return DIALOG_INFO_IGNORED;
        }
    } else {
        if (!tracker->has_version) {
            xmlFreeDoc(doc);
            dialog_info_reset(tracker);
            return DIALOG_INFO_RESUBSCRIBE;
        }
        if (version <= tracker->last_version) {
            xmlFreeDoc(doc);
            return DIALOG_INFO_IGNORED;
        }
        if (version > tracker->last_version + 1) {
            xmlFreeDoc(doc);
            dialog_info_reset(tracker);
            return DIALOG_INFO_RESUBSCRIBE;
        }
    }

    struct dialog_item parsed[DIALOG_INFO_MAX_DIALOGS];
    size_t parsed_count = 0;

    for (xmlNodePtr child = root->children; child != NULL; child = child->next) {
        if (!has_dialog_ns(child) || strcmp((const char *)child->name, "dialog") != 0)
            continue;

        xmlChar *id = xmlGetNoNsProp(child, (const xmlChar *)"id");
        if (!id || !*id || strlen((const char *)id) >= DIALOG_INFO_MAX_ID_LEN) {
            xmlFree(id);
            xmlFreeDoc(doc);
            dialog_info_reset(tracker);
            return DIALOG_INFO_ERR;
        }

        for (size_t i = 0; i < parsed_count; ++i) {
            if (strcmp(parsed[i].id, (const char *)id) == 0) {
                xmlFree(id);
                xmlFreeDoc(doc);
                dialog_info_reset(tracker);
                return DIALOG_INFO_ERR;
            }
        }

        xmlNodePtr state_node = NULL;
        bool duplicate_state = false;
        for (xmlNodePtr sub = child->children; sub != NULL; sub = sub->next) {
            if (has_dialog_ns(sub) && strcmp((const char *)sub->name, "state") == 0) {
                if (state_node != NULL) {
                    duplicate_state = true;
                    break;
                }
                state_node = sub;
            }
        }

        if (!state_node || duplicate_state) {
            xmlFree(id);
            xmlFreeDoc(doc);
            dialog_info_reset(tracker);
            return DIALOG_INFO_ERR;
        }

        xmlChar *state_text = xmlNodeGetContent(state_node);
        enum dialog_item_state item_state = DIALOG_ITEM_PENDING;
        bool state_ok = parse_dialog_state((const char *)state_text, &item_state);
        xmlFree(state_text);

        if (!state_ok || parsed_count >= DIALOG_INFO_MAX_DIALOGS) {
            xmlFree(id);
            xmlFreeDoc(doc);
            dialog_info_reset(tracker);
            return DIALOG_INFO_ERR;
        }

        copy_str(parsed[parsed_count].id, sizeof(parsed[parsed_count].id), (const char *)id);
        parsed[parsed_count].state = item_state;
        parsed_count++;
        xmlFree(id);
    }

    xmlFreeDoc(doc);

    if (is_full) {
        tracker->dialog_count = 0;
        for (size_t i = 0; i < parsed_count; ++i) {
            if (parsed[i].state == DIALOG_ITEM_TERMINATED)
                continue;
            tracker->dialogs[tracker->dialog_count++] = parsed[i];
        }
    } else {
        struct dialog_item staged[DIALOG_INFO_MAX_DIALOGS];
        size_t staged_count = tracker->dialog_count;
        if (staged_count > 0) {
            memcpy(staged, tracker->dialogs, staged_count * sizeof(staged[0]));
        }

        for (size_t i = 0; i < parsed_count; ++i) {
            ptrdiff_t found = -1;
            for (size_t j = 0; j < staged_count; ++j) {
                if (strcmp(staged[j].id, parsed[i].id) == 0) {
                    found = (ptrdiff_t)j;
                    break;
                }
            }
            if (parsed[i].state == DIALOG_ITEM_TERMINATED) {
                if (found >= 0) {
                    size_t idx = (size_t)found;
                    if (idx + 1 < staged_count) {
                        memmove(&staged[idx],
                                &staged[idx + 1],
                                (staged_count - idx - 1) * sizeof(staged[0]));
                    }
                    staged_count--;
                }
            } else if (found >= 0) {
                staged[(size_t)found].state = parsed[i].state;
            } else {
                if (staged_count >= DIALOG_INFO_MAX_DIALOGS) {
                    dialog_info_reset(tracker);
                    return DIALOG_INFO_ERR;
                }
                staged[staged_count++] = parsed[i];
            }
        }

        tracker->dialog_count = staged_count;
        if (staged_count > 0) {
            memcpy(tracker->dialogs, staged, staged_count * sizeof(staged[0]));
        }
    }

    tracker->has_version = true;
    tracker->last_version = version;
    tracker->state = compute_aggregate_state(tracker);
    return DIALOG_INFO_OK;
}
