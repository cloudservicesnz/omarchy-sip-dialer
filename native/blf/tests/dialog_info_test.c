#undef NDEBUG

#include "dialog_info.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void test_full_and_partial_transitions(void)
{
    struct dialog_info_tracker t;
    dialog_info_init(&t, "101", "tenant-a.example.invalid");
    assert(t.state == BLF_STATE_UNKNOWN);

    /* Empty full snapshot => Free */
    const char *full_free =
        "<?xml version=\"1.0\"?>"
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\"/>";
    assert(dialog_info_apply(&t, full_free, strlen(full_free)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_FREE);

    /* Contiguous partial with early dialog => Ringing */
    const char *partial_early =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"2\" state=\"partial\" entity=\"sip:101@TENANT-A.EXAMPLE.INVALID\">"
        "  <dialog id=\"d1\"><state>early</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, partial_early, strlen(partial_early)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_RINGING);

    /* Confirmed takes precedence over early => Busy */
    const char *partial_confirmed =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"3\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d2\"><state>confirmed</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, partial_confirmed, strlen(partial_confirmed)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_BUSY);

    /* Older version is ignored */
    assert(dialog_info_apply(&t, partial_early, strlen(partial_early)) == DIALOG_INFO_IGNORED);
    assert(t.state == BLF_STATE_BUSY);

    /* Terminate confirmed dialog => back to Ringing (d1 still early) */
    const char *partial_term_d2 =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"4\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d2\"><state>terminated</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, partial_term_d2, strlen(partial_term_d2)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_RINGING);

    /* Terminate d1 => Free */
    const char *partial_term_d1 =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"5\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d1\"><state>terminated</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, partial_term_d1, strlen(partial_term_d1)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_FREE);
}

static void test_partial_version_gap_triggers_resubscribe(void)
{
    struct dialog_info_tracker t;
    dialog_info_init(&t, "101", "tenant-a.example.invalid");

    /* Partial before any full triggers resubscribe */
    const char *partial_first =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\"/>";
    assert(dialog_info_apply(&t, partial_first, strlen(partial_first)) == DIALOG_INFO_RESUBSCRIBE);
    assert(t.state == BLF_STATE_UNKNOWN);

    const char *full_v1 =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\"/>";
    assert(dialog_info_apply(&t, full_v1, strlen(full_v1)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_FREE);

    /* Jump from 1 to 3 => gap => Unknown + resubscribe */
    const char *partial_v3 =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"3\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d1\"><state>confirmed</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, partial_v3, strlen(partial_v3)) == DIALOG_INFO_RESUBSCRIBE);
    assert(t.state == BLF_STATE_UNKNOWN);
}

static void test_security_and_validation_rejections(void)
{
    struct dialog_info_tracker t;
    dialog_info_init(&t, "101", "tenant-a.example.invalid");

    /* Tenant mismatch */
    const char *wrong_tenant =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-b.example.invalid\"/>";
    assert(dialog_info_apply(&t, wrong_tenant, strlen(wrong_tenant)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);

    /* Extension mismatch */
    const char *wrong_ext =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:102@tenant-a.example.invalid\"/>";
    assert(dialog_info_apply(&t, wrong_ext, strlen(wrong_ext)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);

    /* Wrong namespace */
    const char *wrong_ns =
        "<dialog-info xmlns=\"urn:example:wrong\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\"/>";
    assert(dialog_info_apply(&t, wrong_ns, strlen(wrong_ns)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);

    /* DTD / external entity blocked */
    const char *with_dtd =
        "<?xml version=\"1.0\"?>"
        "<!DOCTYPE dialog-info [<!ENTITY xxe SYSTEM \"file:///etc/passwd\">]>"
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\"/>";
    assert(dialog_info_apply(&t, with_dtd, strlen(with_dtd)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);

    /* Malformed XML */
    const char *malformed = "<dialog-info><unclosed>";
    assert(dialog_info_apply(&t, malformed, strlen(malformed)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);

    /* Pending state (trying) => Unknown */
    const char *trying_only =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d1\"><state>trying</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, trying_only, strlen(trying_only)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_UNKNOWN);
}

static void test_err_resets_tracker_for_subsequent_partial(void)
{
    struct dialog_info_tracker t;
    dialog_info_init(&t, "101", "tenant-a.example.invalid");

    const char *full_busy =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d1\"><state>confirmed</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, full_busy, strlen(full_busy)) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_BUSY);

    /* Error resets tracker so a subsequent partial cannot merge onto stale state. */
    const char *bad_xml = "<dialog-info><broken>";
    assert(dialog_info_apply(&t, bad_xml, strlen(bad_xml)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);
    assert(!t.has_version);
    assert(t.dialog_count == 0);

    const char *partial_v2 =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"2\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d1\"><state>terminated</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, partial_v2, strlen(partial_v2)) == DIALOG_INFO_RESUBSCRIBE);
    assert(t.state == BLF_STATE_UNKNOWN);
}

static void test_partial_over_max_dialogs_resets_transactionally(void)
{
    struct dialog_info_tracker t;
    dialog_info_init(&t, "101", "tenant-a.example.invalid");

    char xml[8192];
    size_t pos = 0;
    pos += (size_t)snprintf(
        xml + pos, sizeof(xml) - pos,
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"1\" state=\"full\" entity=\"sip:101@tenant-a.example.invalid\">");
    for (int i = 0; i < DIALOG_INFO_MAX_DIALOGS; ++i) {
        pos += (size_t)snprintf(
            xml + pos, sizeof(xml) - pos,
            "<dialog id=\"d%d\"><state>early</state></dialog>", i);
    }
    pos += (size_t)snprintf(xml + pos, sizeof(xml) - pos, "</dialog-info>");

    assert(dialog_info_apply(&t, xml, pos) == DIALOG_INFO_OK);
    assert(t.state == BLF_STATE_RINGING);
    assert(t.dialog_count == DIALOG_INFO_MAX_DIALOGS);

    /* Partial adding a new dialog beyond DIALOG_INFO_MAX_DIALOGS fails and resets. */
    const char *overflow_partial =
        "<dialog-info xmlns=\"urn:ietf:params:xml:ns:dialog-info\""
        " version=\"2\" state=\"partial\" entity=\"sip:101@tenant-a.example.invalid\">"
        "  <dialog id=\"d0\"><state>confirmed</state></dialog>"
        "  <dialog id=\"overflow\"><state>early</state></dialog>"
        "</dialog-info>";
    assert(dialog_info_apply(&t, overflow_partial, strlen(overflow_partial)) == DIALOG_INFO_ERR);
    assert(t.state == BLF_STATE_UNKNOWN);
    assert(!t.has_version);
    assert(t.dialog_count == 0);
}

int main(void)
{
    test_full_and_partial_transitions();
    test_partial_version_gap_triggers_resubscribe();
    test_security_and_validation_rejections();
    test_err_resets_tracker_for_subsequent_partial();
    test_partial_over_max_dialogs_resets_transactionally();
    printf("dialog_info_test passed\n");
    return 0;
}
