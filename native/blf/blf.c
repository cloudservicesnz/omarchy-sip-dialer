#define _POSIX_C_SOURCE 200809L

#include "dialog_info.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <re.h>
#include <baresip.h>

#define BLF_DEFAULT_EXPIRES_SEC 600
#define BLF_RECONCILE_INTERVAL_MS 1000
#define BLF_MIN_BACKOFF_MS 2000
#define BLF_DEACTIVATED_MIN_BACKOFF_MS 1000
#define BLF_MAX_BACKOFF_MS 60000
#define BLF_MAX_RETRY_AFTER_MS 300000
#define BLF_MAX_WATCHES 100

struct blf_scope {
    char username[128];
    char extension[128];
    char server[256];
    int port;
    char transport[16];
};

struct blf_watch_cfg {
    struct blf_scope scope;
    char domain[256];
    int64_t revision;
    size_t ext_count;
    char extensions[BLF_MAX_WATCHES][32];
};

struct blf_sub {
    struct le le;
    char extension[32];
    char tenant[256];
    struct sipsub *sipsub;
    struct dialog_info_tracker tracker;
    int64_t lease_deadline_mono_ms;
    int64_t retry_at_ms;
    uint32_t backoff_ms;
    bool denied;
    bool resubscribe_pending;
    struct tmr resub_tmr;
};

static struct {
    struct list subs;
    struct tmr tick_tmr;
    struct blf_scope active_scope;
    char active_domain[256];
    int64_t active_revision;
    bool has_active_cfg;
    bool ua_warned;
    bool initialized;
} blf_ctx;

static void reconcile_subscriptions(void);
static void publish_snapshot(void);

static int64_t mono_ms(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
        return 0;
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

static void copy_lower(char *dst, size_t dst_size, const char *src)
{
    if (dst_size == 0)
        return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t i = 0;
    for (; src[i] && i + 1 < dst_size; ++i)
        dst[i] = (char)tolower((unsigned char)src[i]);
    dst[i] = '\0';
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

static bool scope_equals(const struct blf_scope *a, const struct blf_scope *b)
{
    return strcmp(a->username, b->username) == 0 &&
           strcmp(a->extension, b->extension) == 0 &&
           strcmp(a->server, b->server) == 0 &&
           a->port == b->port &&
           strcmp(a->transport, b->transport) == 0;
}

static bool is_numeric_ext(const char *s)
{
    if (!s || !*s)
        return false;
    size_t len = 0;
    for (const char *p = s; *p; ++p) {
        if (*p < '0' || *p > '9')
            return false;
        len++;
    }
    return len >= 1 && len <= 16;
}

static bool is_valid_domain(const char *s)
{
    if (!s || !*s)
        return false;
    size_t len = strlen(s);
    if (len > 253)
        return false;
    size_t label_len = 0;
    for (size_t i = 0; i < len; ++i) {
        unsigned char c = (unsigned char)s[i];
        if (c == '.') {
            if (label_len == 0 || label_len > 63 || s[i - 1] == '-')
                return false;
            label_len = 0;
        } else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                   (c >= '0' && c <= '9') || c == '-') {
            if (label_len == 0 && c == '-')
                return false;
            label_len++;
            if (label_len > 63)
                return false;
        } else {
            return false;
        }
    }
    return label_len > 0 && s[len - 1] != '-';
}

static bool is_valid_server_host(const char *s)
{
    if (!s || !*s)
        return false;
    size_t len = strlen(s);
    if (len > 253)
        return false;
    if (is_valid_domain(s))
        return true;

    /* Allow IPv6 literal (with or without surrounding brackets). */
    const char *p = s;
    const char *end = s + len;
    if (*p == '[') {
        if (len < 3 || *(end - 1) != ']')
            return false;
        ++p;
        --end;
    }
    bool has_colon = false;
    for (; p < end; ++p) {
        unsigned char c = (unsigned char)*p;
        if (c == ':') {
            has_colon = true;
        } else if (!isxdigit(c) && c != '.') {
            return false;
        }
    }
    return has_colon;
}

static bool is_valid_transport(const char *s)
{
    return s != NULL &&
           (strcmp(s, "udp") == 0 ||
            strcmp(s, "tcp") == 0 ||
            strcmp(s, "tls") == 0 ||
            strcmp(s, "wss") == 0);
}

static bool is_safe_user_token(const char *s)
{
    if (!s || !*s)
        return false;
    size_t len = 0;
    for (const char *p = s; *p; ++p) {
        unsigned char c = (unsigned char)*p;
        if (c <= 0x20 || c >= 0x7f ||
            c == '@' || c == ';' || c == '?' || c == '<' || c == '>' || c == '"')
            return false;
        len++;
        if (len > 127)
            return false;
    }
    return true;
}

static char *read_file_bounded(const char *path, size_t max_bytes, size_t *out_len)
{
    FILE *fp = fopen(path, "rb");
    if (!fp)
        return NULL;

    char *buf = malloc(max_bytes + 1);
    if (!buf) {
        fclose(fp);
        return NULL;
    }

    size_t n = fread(buf, 1, max_bytes + 1, fp);
    int err = ferror(fp);
    fclose(fp);

    if (err || n > max_bytes) {
        free(buf);
        return NULL;
    }

    buf[n] = '\0';
    if (out_len)
        *out_len = n;
    return buf;
}

static bool load_sip_scope(struct blf_scope *scope)
{
    const char *home = getenv("HOME");
    if (!home || !*home)
        return false;

    char path[PATH_MAX];
    int n = snprintf(path, sizeof(path), "%s/.config/omarchy/sip.json", home);
    if (n <= 0 || (size_t)n >= sizeof(path))
        return false;

    size_t len = 0;
    char *raw = read_file_bounded(path, 65536, &len);
    if (!raw)
        return false;

    struct odict *od = NULL;
    int err = json_decode_odict(&od, 8, raw, len, 8);
    free(raw);
    if (err || !od)
        return false;

    const char *username = odict_string(od, "username");
    const char *extension = odict_string(od, "extension");
    const char *server = odict_string(od, "server");
    const char *transport = odict_string(od, "transport");
    int64_t port = 5060;
    const struct odict_entry *port_entry = odict_lookup(od, "port");
    if (port_entry) {
        enum odict_type ptype = odict_entry_type(port_entry);
        if (ptype == ODICT_INT) {
            port = odict_entry_int(port_entry);
        } else if (ptype == ODICT_STRING) {
            const char *pstr = odict_entry_str(port_entry);
            if (pstr && *pstr) {
                char *endp = NULL;
                long parsed = strtol(pstr, &endp, 10);
                if (endp && *endp == '\0')
                    port = parsed;
                else
                    port = 0;
            }
        }
    }

    char norm_server[256];
    char norm_transport[16];
    copy_lower(norm_server, sizeof(norm_server), server);
    copy_lower(norm_transport, sizeof(norm_transport),
               (transport && *transport) ? transport : "udp");

    bool ok = is_safe_user_token(username) &&
              is_valid_server_host(norm_server) &&
              port > 0 && port <= 65535 &&
              is_valid_transport(norm_transport);

    if (ok) {
        memset(scope, 0, sizeof(*scope));
        copy_str(scope->username, sizeof(scope->username), username);
        if (extension && *extension && is_safe_user_token(extension))
            copy_str(scope->extension, sizeof(scope->extension), extension);
        copy_str(scope->server, sizeof(scope->server), norm_server);
        scope->port = (int)port;
        copy_str(scope->transport, sizeof(scope->transport), norm_transport);
    }

    mem_deref(od);
    return ok;
}

static bool load_watch_config(struct blf_watch_cfg *cfg)
{
    memset(cfg, 0, sizeof(*cfg));
    if (!load_sip_scope(&cfg->scope))
        return false;

    const char *home = getenv("HOME");
    if (!home || !*home)
        return false;

    char path[PATH_MAX];
    int n = snprintf(path, sizeof(path), "%s/.config/omarchy/sip_speed_dial.json", home);
    if (n <= 0 || (size_t)n >= sizeof(path))
        return false;

    size_t len = 0;
    char *raw = read_file_bounded(path, 262144, &len);
    if (!raw) {
        /* Missing speed dial file means empty watches, revision 0. */
        return true;
    }

    struct odict *od = NULL;
    int err = json_decode_odict(&od, 16, raw, len, 16);
    free(raw);
    if (err || !od)
        return false;

    uint64_t version = 0;
    if (!odict_get_number(od, &version, "version") || version != 1) {
        mem_deref(od);
        return false;
    }

    const struct odict *accounts = odict_get_object(od, "accounts");
    if (!accounts) {
        mem_deref(od);
        return false;
    }

    char scope_key[512];
    n = snprintf(scope_key, sizeof(scope_key), "%s@%s:%d;%s",
                 cfg->scope.username, cfg->scope.server,
                 cfg->scope.port, cfg->scope.transport);
    if (n <= 0 || (size_t)n >= sizeof(scope_key)) {
        mem_deref(od);
        return false;
    }

    const struct odict *bucket = odict_get_object(accounts, scope_key);
    if (!bucket) {
        mem_deref(od);
        return true;
    }

    uint64_t rev = 0;
    if (odict_get_number(bucket, &rev, "revision"))
        cfg->revision = (int64_t)rev;

    const char *domain = odict_string(bucket, "domain");
    if (domain && *domain) {
        char norm_domain[256];
        copy_lower(norm_domain, sizeof(norm_domain), domain);
        if (is_valid_domain(norm_domain))
            copy_str(cfg->domain, sizeof(cfg->domain), norm_domain);
    }

    const struct odict *entries = odict_get_array(bucket, "entries");
    if (entries && cfg->domain[0] != '\0') {
        struct le *le;
        LIST_FOREACH(&entries->lst, le) {
            const struct odict_entry *item = le->data;
            if (!item || odict_entry_type(item) != ODICT_OBJECT)
                continue;
            const struct odict *entry_obj = odict_entry_object(item);
            if (!entry_obj)
                continue;
            bool watch = false;
            if (!odict_get_boolean(entry_obj, &watch, "watch") || !watch)
                continue;
            const char *num = odict_string(entry_obj, "number");
            if (!is_numeric_ext(num))
                continue;

            bool dup = false;
            for (size_t i = 0; i < cfg->ext_count; ++i) {
                if (strcmp(cfg->extensions[i], num) == 0) {
                    dup = true;
                    break;
                }
            }
            if (!dup && cfg->ext_count < BLF_MAX_WATCHES) {
                copy_str(cfg->extensions[cfg->ext_count],
                         sizeof(cfg->extensions[cfg->ext_count]), num);
                cfg->ext_count++;
            }
        }
    }

    mem_deref(od);
    return true;
}

static bool host_matches_scope(const struct pl *ua_host, const char *scope_server)
{
    if (pl_strcasecmp(ua_host, scope_server) == 0)
        return true;

    /* Match bracketed vs unbracketed IPv6 literals. */
    size_t slen = strlen(scope_server);
    if (slen >= 3 && scope_server[0] == '[' && scope_server[slen - 1] == ']') {
        struct pl unbracketed = {scope_server + 1, slen - 2};
        return pl_casecmp(ua_host, &unbracketed) == 0;
    }
    return false;
}

static bool ua_matches_scope(struct ua *ua, const struct blf_scope *scope)
{
    static const struct pl tp_name = PL("transport");
    struct account *acc = ua_account(ua);
    if (!acc)
        return false;

    const struct uri *luri = account_luri(acc);
    if (!luri)
        return false;

    bool user_ok = (pl_strcmp(&luri->user, scope->username) == 0) ||
                   (scope->extension[0] != '\0' &&
                    pl_strcmp(&luri->user, scope->extension) == 0);
    if (!user_ok)
        return false;

    if (!host_matches_scope(&luri->host, scope->server))
        return false;

    int ua_port = luri->port ? (int)luri->port : 5060;
    if (ua_port != scope->port)
        return false;

    struct pl tp = PL_INIT;
    if (uri_param_get(&luri->params, &tp_name, &tp) == 0) {
        if (pl_strcasecmp(&tp, scope->transport) != 0)
            return false;
    } else if (strcmp(scope->transport, "udp") != 0) {
        return false;
    }

    return true;
}

static struct ua *find_unique_registered_ua(const struct blf_scope *scope)
{
    struct ua *matched = NULL;
    size_t count = 0;
    struct le *le;

    LIST_FOREACH(uag_list(), le) {
        struct ua *ua = le->data;
        if (ua_matches_scope(ua, scope)) {
            matched = ua;
            count++;
        }
    }

    if (count != 1 || !matched || !ua_isregistered(matched))
        return NULL;
    return matched;
}

static void blf_sub_destructor(void *arg)
{
    struct blf_sub *sub = arg;
    tmr_cancel(&sub->resub_tmr);
    list_unlink(&sub->le);
    struct sipsub *s = sub->sipsub;
    sub->sipsub = NULL;
    mem_deref(s);
}

static void clear_all_subscriptions(void)
{
    list_flush(&blf_ctx.subs);
}

static int auth_handler(char **username, char **password, const char *realm, void *arg)
{
    return account_auth(arg, username, password, realm);
}

static uint32_t next_jittered_backoff_ms(struct blf_sub *sub, uint32_t min_ms)
{
    if (sub->backoff_ms == 0) {
        sub->backoff_ms = min_ms;
    } else if (sub->backoff_ms < BLF_MAX_BACKOFF_MS) {
        uint32_t doubled = sub->backoff_ms * 2;
        sub->backoff_ms = doubled > BLF_MAX_BACKOFF_MS ? BLF_MAX_BACKOFF_MS : doubled;
    }
    uint32_t base = sub->backoff_ms;
    uint32_t span = base / 2; /* +/- 25% jitter */
    uint32_t offset = span ? (rand_u32() % span) : 0;
    return base - (span / 2) + offset;
}

static void resubscribe_timer_cb(void *arg)
{
    struct blf_sub *sub = arg;
    sub->resubscribe_pending = false;
    struct sipsub *s = sub->sipsub;
    sub->sipsub = NULL;
    mem_deref(s);
    dialog_info_reset(&sub->tracker);
    sub->lease_deadline_mono_ms = 0;
    sub->retry_at_ms = 0;
    reconcile_subscriptions();
}

static void schedule_resubscribe(struct blf_sub *sub, uint32_t delay_ms)
{
    if (sub->resubscribe_pending)
        return;
    sub->resubscribe_pending = true;
    sub->lease_deadline_mono_ms = 0;
    tmr_start(&sub->resub_tmr, delay_ms, resubscribe_timer_cb, sub);
}

static void notify_handler(struct sip *sip, const struct sip_msg *msg, void *arg)
{
    struct blf_sub *sub = arg;
    const struct sip_hdr *hdr = sip_msg_hdr(msg, SIP_HDR_SUBSCRIPTION_STATE);
    const struct sip_hdr *ev_hdr = sip_msg_hdr(msg, SIP_HDR_EVENT);
    struct sipevent_substate ss;
    struct sipevent_event se;
    memset(&ss, 0, sizeof(ss));
    memset(&se, 0, sizeof(se));

    bool has_ss = hdr && sipevent_substate_decode(&ss, &hdr->val) == 0;
    bool valid_event = ev_hdr &&
                       sipevent_event_decode(&se, &ev_hdr->val) == 0 &&
                       pl_strcasecmp(&se.event, "dialog") == 0;

    (void)sip_treply(NULL, sip, msg, 200, "OK");

    if (!has_ss || !valid_event) {
        dialog_info_reset(&sub->tracker);
        sub->lease_deadline_mono_ms = 0;
        schedule_resubscribe(sub, next_jittered_backoff_ms(sub, BLF_MIN_BACKOFF_MS));
        publish_snapshot();
        return;
    }

    if (ss.state == SIPEVENT_TERMINATED) {
        dialog_info_reset(&sub->tracker);
        sub->lease_deadline_mono_ms = 0;
        publish_snapshot();
        return;
    }

    if (ss.state == SIPEVENT_PENDING) {
        sub->tracker.state = BLF_STATE_UNKNOWN;
        sub->lease_deadline_mono_ms = 0;
        publish_snapshot();
        return;
    }

    /* Active subscription: require positive parsed expires (fail closed). */
    uint32_t expires_sec = pl_isset(&ss.expires) ? pl_u32(&ss.expires) : 0;
    if (expires_sec > 0) {
        sub->lease_deadline_mono_ms = mono_ms() + (int64_t)expires_sec * 1000;
    } else {
        sub->lease_deadline_mono_ms = 0;
    }

    size_t body_len = mbuf_get_left(msg->mb);
    if (body_len > 0) {
        if (!msg_ctype_cmp(&msg->ctyp, "application", "dialog-info+xml")) {
            dialog_info_reset(&sub->tracker);
            sub->lease_deadline_mono_ms = 0;
            schedule_resubscribe(sub, next_jittered_backoff_ms(sub, BLF_MIN_BACKOFF_MS));
            publish_snapshot();
            return;
        }

        enum dialog_info_result res = dialog_info_apply(
            &sub->tracker,
            (const char *)mbuf_buf(msg->mb),
            body_len
        );
        if (res == DIALOG_INFO_OK) {
            sub->backoff_ms = 0;
        } else if (res == DIALOG_INFO_RESUBSCRIBE) {
            uint32_t delay = sub->backoff_ms == 0
                ? 50
                : next_jittered_backoff_ms(sub, BLF_DEACTIVATED_MIN_BACKOFF_MS);
            if (sub->backoff_ms == 0)
                sub->backoff_ms = BLF_DEACTIVATED_MIN_BACKOFF_MS;
            schedule_resubscribe(sub, delay);
        } else if (res == DIALOG_INFO_ERR) {
            schedule_resubscribe(sub, next_jittered_backoff_ms(sub, BLF_MIN_BACKOFF_MS));
        }
    } else if (expires_sec > 0) {
        sub->backoff_ms = 0;
    }

    publish_snapshot();
}

static void close_handler(int err,
                          const struct sip_msg *msg,
                          const struct sipevent_substate *substate,
                          void *arg)
{
    struct blf_sub *sub = arg;
    (void)err;

    struct sipsub *s = sub->sipsub;
    sub->sipsub = NULL;
    mem_deref(s);
    dialog_info_reset(&sub->tracker);
    sub->lease_deadline_mono_ms = 0;

    if (sub->resubscribe_pending) {
        publish_snapshot();
        return;
    }

    bool permanent_deny = false;
    if (msg && (msg->scode == 403 || msg->scode == 404 || msg->scode == 405 ||
                msg->scode == 489 || msg->scode == 603)) {
        permanent_deny = true;
    }
    if (substate &&
        (substate->reason == SIPEVENT_REJECTED ||
         substate->reason == SIPEVENT_NORESOURCE)) {
        permanent_deny = true;
    }

    if (permanent_deny) {
        sub->denied = true;
        publish_snapshot();
        return;
    }

    int64_t delay_ms = 0;
    if (substate && pl_isset(&substate->retry_after)) {
        uint32_t ra_secs = pl_u32(&substate->retry_after);
        if (ra_secs > 0)
            delay_ms = (int64_t)ra_secs * 1000;
    } else if (msg) {
        const struct sip_hdr *ra = sip_msg_hdr(msg, SIP_HDR_RETRY_AFTER);
        if (ra && pl_isset(&ra->val)) {
            uint32_t secs = pl_u32(&ra->val);
            if (secs > 0)
                delay_ms = (int64_t)secs * 1000;
        }
    }

    if (delay_ms > 0) {
        if (delay_ms > BLF_MAX_RETRY_AFTER_MS)
            delay_ms = BLF_MAX_RETRY_AFTER_MS;
    } else if (substate && substate->reason == SIPEVENT_DEACTIVATED) {
        delay_ms = (int64_t)next_jittered_backoff_ms(sub, BLF_DEACTIVATED_MIN_BACKOFF_MS);
    } else {
        delay_ms = (int64_t)next_jittered_backoff_ms(sub, BLF_MIN_BACKOFF_MS);
    }

    sub->retry_at_ms = mono_ms() + delay_ms;
    publish_snapshot();
}

static int subscribe_ext(struct blf_sub *sub, struct ua *ua)
{
    if (!is_numeric_ext(sub->extension) || !is_valid_domain(sub->tenant))
        return EINVAL;

    char target_uri[320];
    int n = snprintf(target_uri, sizeof(target_uri), "sip:%s@%s",
                     sub->extension, sub->tenant);
    if (n <= 0 || (size_t)n >= sizeof(target_uri))
        return EINVAL;

    const char *routev[1] = {NULL};
    char fallback_route[384];
    const char *outbound = ua_outbound(ua);
    if (outbound && *outbound) {
        routev[0] = outbound;
    } else {
        const char *srv = blf_ctx.active_scope.server;
        bool bare_ipv6 = (strchr(srv, ':') != NULL && srv[0] != '[');
        if (bare_ipv6) {
            n = snprintf(fallback_route, sizeof(fallback_route),
                         "sip:[%s]:%d;transport=%s",
                         srv,
                         blf_ctx.active_scope.port,
                         blf_ctx.active_scope.transport);
        } else {
            n = snprintf(fallback_route, sizeof(fallback_route),
                         "sip:%s:%d;transport=%s",
                         srv,
                         blf_ctx.active_scope.port,
                         blf_ctx.active_scope.transport);
        }
        if (n <= 0 || (size_t)n >= sizeof(fallback_route))
            return EINVAL;
        routev[0] = fallback_route;
    }

    struct account *acc = ua_account(ua);
    if (!acc)
        return EINVAL;

    int err = sipevent_subscribe(
        &sub->sipsub,
        uag_sipevent_sock(),
        target_uri,
        NULL,
        account_aor(acc),
        "dialog",
        NULL,
        BLF_DEFAULT_EXPIRES_SEC,
        ua_cuser(ua),
        routev,
        routev[0] ? 1 : 0,
        auth_handler,
        acc,
        true,
        NULL,
        notify_handler,
        close_handler,
        sub,
        "Accept: application/dialog-info+xml\r\n"
    );

    if (err) {
        warning("omarchy_blf: subscribe %s failed: %m\n", sub->extension, err);
        sub->sipsub = NULL;
        sub->retry_at_ms = mono_ms() + (int64_t)next_jittered_backoff_ms(sub, BLF_MIN_BACKOFF_MS);
    }
    return err;
}

static struct blf_sub *find_sub(const char *ext)
{
    struct le *le;
    LIST_FOREACH(&blf_ctx.subs, le) {
        struct blf_sub *sub = le->data;
        if (strcmp(sub->extension, ext) == 0)
            return sub;
    }
    return NULL;
}

static void write_json_escaped(FILE *fp, const char *s)
{
    fputc('"', fp);
    for (const unsigned char *p = (const unsigned char *)s; p && *p; ++p) {
        switch (*p) {
        case '"':
            fputs("\\\"", fp);
            break;
        case '\\':
            fputs("\\\\", fp);
            break;
        case '\n':
            fputs("\\n", fp);
            break;
        case '\r':
            fputs("\\r", fp);
            break;
        case '\t':
            fputs("\\t", fp);
            break;
        default:
            if (*p < 0x20)
                fprintf(fp, "\\u%04x", (unsigned)*p);
            else
                fputc((int)*p, fp);
            break;
        }
    }
    fputc('"', fp);
}

static void publish_snapshot(void)
{
    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    if (!runtime_dir || !*runtime_dir || !blf_ctx.has_active_cfg)
        return;

    char dir_path[PATH_MAX];
    char final_path[PATH_MAX];
    char tmp_path[PATH_MAX];

    int n = snprintf(dir_path, sizeof(dir_path), "%s/omarchy-dialer", runtime_dir);
    if (n <= 0 || (size_t)n >= sizeof(dir_path))
        return;

    if (mkdir(dir_path, 0700) != 0 && errno != EEXIST)
        return;
    (void)chmod(dir_path, 0700);

    n = snprintf(final_path, sizeof(final_path), "%s/blf.json", dir_path);
    if (n <= 0 || (size_t)n >= sizeof(final_path))
        return;

    n = snprintf(tmp_path, sizeof(tmp_path), "%s/.blf.json.XXXXXX", dir_path);
    if (n <= 0 || (size_t)n >= sizeof(tmp_path))
        return;

    int fd = mkstemp(tmp_path);
    if (fd < 0)
        return;

    if (fchmod(fd, 0600) != 0) {
        close(fd);
        unlink(tmp_path);
        return;
    }

    FILE *fp = fdopen(fd, "wb");
    if (!fp) {
        close(fd);
        unlink(tmp_path);
        return;
    }

    int64_t now_ms = mono_ms();
    fputs("{\n  \"version\": 1,\n  \"scope\": {\n    \"username\": ", fp);
    write_json_escaped(fp, blf_ctx.active_scope.username);
    fputs(",\n    \"server\": ", fp);
    write_json_escaped(fp, blf_ctx.active_scope.server);
    fprintf(fp, ",\n    \"port\": %d,\n    \"transport\": ", blf_ctx.active_scope.port);
    write_json_escaped(fp, blf_ctx.active_scope.transport);
    fputs("\n  },\n  \"domain\": ", fp);
    write_json_escaped(fp, blf_ctx.active_domain);
    fprintf(fp, ",\n  \"revision\": %" PRId64 ",\n  \"heartbeat_mono_ms\": %" PRId64 ",\n  \"extensions\": {",
            blf_ctx.active_revision, now_ms);

    bool first = true;
    struct le *le;
    LIST_FOREACH(&blf_ctx.subs, le) {
        struct blf_sub *sub = le->data;
        enum blf_state st = sub->tracker.state;
        int64_t deadline = sub->lease_deadline_mono_ms;
        if (deadline <= 0 || now_ms > deadline)
            st = BLF_STATE_UNKNOWN;

        fputs(first ? "\n    " : ",\n    ", fp);
        first = false;
        write_json_escaped(fp, sub->extension);
        fprintf(fp, ": {\"state\": \"%s\", \"lease_deadline_mono_ms\": %" PRId64 "}",
                blf_state_name(st), deadline);
    }

    fputs(first ? "}\n}\n" : "\n  }\n}\n", fp);

    int ok = (fflush(fp) == 0 && fsync(fileno(fp)) == 0 && !ferror(fp));
    if (fclose(fp) != 0)
        ok = 0;

    if (!ok || rename(tmp_path, final_path) != 0)
        unlink(tmp_path);
}

static void reconcile_subscriptions(void)
{
    struct blf_watch_cfg cfg;
    if (!load_watch_config(&cfg)) {
        clear_all_subscriptions();
        publish_snapshot();
        return;
    }

    bool scope_or_domain_changed =
        !blf_ctx.has_active_cfg ||
        !scope_equals(&blf_ctx.active_scope, &cfg.scope) ||
        strcmp(blf_ctx.active_domain, cfg.domain) != 0;

    bool rev_changed = !blf_ctx.has_active_cfg || blf_ctx.active_revision != cfg.revision;

    blf_ctx.active_scope = cfg.scope;
    copy_str(blf_ctx.active_domain, sizeof(blf_ctx.active_domain), cfg.domain);
    blf_ctx.active_revision = cfg.revision;
    blf_ctx.has_active_cfg = true;

    if (scope_or_domain_changed) {
        blf_ctx.ua_warned = false;
        clear_all_subscriptions();
    }

    struct ua *ua = find_unique_registered_ua(&cfg.scope);
    if (!ua) {
        if (!blf_ctx.ua_warned && cfg.ext_count > 0) {
            warning("omarchy_blf: no unique registered UA matching %s@%s:%d (%s)\n",
                    cfg.scope.username, cfg.scope.server,
                    cfg.scope.port, cfg.scope.transport);
            blf_ctx.ua_warned = true;
        }
        clear_all_subscriptions();
        publish_snapshot();
        return;
    }
    blf_ctx.ua_warned = false;

    if (cfg.domain[0] == '\0') {
        clear_all_subscriptions();
        publish_snapshot();
        return;
    }

    /* Remove subscriptions no longer watched (triggers expiry-0 unsubscribe). */
    struct le *le = blf_ctx.subs.head;
    while (le) {
        struct blf_sub *sub = le->data;
        le = le->next;
        bool still_wanted = false;
        for (size_t i = 0; i < cfg.ext_count; ++i) {
            if (strcmp(cfg.extensions[i], sub->extension) == 0) {
                still_wanted = true;
                break;
            }
        }
        if (!still_wanted) {
            mem_deref(sub);
        } else if (rev_changed) {
            sub->denied = false;
        }
    }

    int64_t now_ms = mono_ms();
    for (size_t i = 0; i < cfg.ext_count; ++i) {
        struct blf_sub *sub = find_sub(cfg.extensions[i]);
        if (!sub) {
            sub = mem_zalloc(sizeof(*sub), blf_sub_destructor);
            if (!sub)
                continue;
            copy_str(sub->extension, sizeof(sub->extension), cfg.extensions[i]);
            copy_str(sub->tenant, sizeof(sub->tenant), cfg.domain);
            dialog_info_init(&sub->tracker, sub->extension, sub->tenant);
            list_append(&blf_ctx.subs, &sub->le, sub);
        }

        if (!sub->sipsub && !sub->denied && !sub->resubscribe_pending && now_ms >= sub->retry_at_ms)
            (void)subscribe_ext(sub, ua);
    }

    publish_snapshot();
}

static void tick_handler(void *arg)
{
    (void)arg;
    reconcile_subscriptions();
    tmr_start(&blf_ctx.tick_tmr, BLF_RECONCILE_INTERVAL_MS, tick_handler, NULL);
}

static void event_handler(enum bevent_ev ev, struct bevent *event, void *arg)
{
    (void)event;
    (void)arg;

    switch (ev) {
    case BEVENT_REGISTER_OK: {
        struct le *le;
        blf_ctx.ua_warned = false;
        LIST_FOREACH(&blf_ctx.subs, le) {
            struct blf_sub *sub = le->data;
            sub->denied = false;
            sub->retry_at_ms = 0;
        }
        reconcile_subscriptions();
        break;
    }
    case BEVENT_REGISTER_FAIL:
    case BEVENT_UNREGISTERING:
        clear_all_subscriptions();
        publish_snapshot();
        break;
    case BEVENT_SHUTDOWN:
    case BEVENT_EXIT:
        clear_all_subscriptions();
        break;
    default:
        break;
    }
}

static int module_init(void)
{
    memset(&blf_ctx, 0, sizeof(blf_ctx));
    int err = bevent_register(event_handler, NULL);
    if (err)
        return err;

    blf_ctx.initialized = true;
    reconcile_subscriptions();
    tmr_start(&blf_ctx.tick_tmr, BLF_RECONCILE_INTERVAL_MS, tick_handler, NULL);
    return 0;
}

static int module_close(void)
{
    if (!blf_ctx.initialized)
        return 0;

    tmr_cancel(&blf_ctx.tick_tmr);
    bevent_unregister(event_handler);
    clear_all_subscriptions();
    blf_ctx.initialized = false;
    return 0;
}

EXPORT_SYM const struct mod_export DECL_EXPORTS(omarchy_blf) = {
    "omarchy_blf",
    "application",
    module_init,
    module_close,
};
