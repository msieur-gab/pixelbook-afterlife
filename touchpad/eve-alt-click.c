/*
 * eve-alt-click — Alt + touchpad press = right-click, on a Pixelbook (eve).
 *
 * Linux has no setting for "modifier + click = right-click" (macOS has Ctrl+click,
 * ChromeOS has Alt+click). This small root service adds Alt+click, using only the kernel's own
 * input interfaces (evdev + uinput): no libraries, no runtime.
 *
 *   1. It takes the real touchpad for itself (EVIOCGRAB) and re-creates it as
 *      an identical virtual touchpad, so libinput / GNOME keep all their
 *      touchpad behaviour (gestures, scrolling, palm detection, two-finger
 *      press, and the Google Eve quirks: the copy's name still matches them).
 *   2. It forwards every event unchanged, except one: a press of the pad
 *      (BTN_LEFT) while Alt is held on any keyboard. That press is sent
 *      instead as BTN_RIGHT from a tiny virtual mouse. The release that
 *      follows is converted too, even if Alt was let go first.
 *
 * Why a separate virtual mouse: libinput ignores any button other than
 * BTN_LEFT coming from a clickpad, so the right button has to come from a
 * device libinput treats as a plain pointer. The pointer is shared, so the
 * right-click lands where the cursor is.
 *
 * Only presses are caught, not light taps: libinput turns taps into clicks
 * later, after this service has seen the input.
 *
 * Fail-safe: if this process stops for any reason, the kernel releases the
 * grab and the real touchpad works natively again straight away.
 *
 * Build: gcc -O2 -Wall -Wextra -o eve-alt-click eve-alt-click.c
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define TOUCHPAD_NAME  "ACPI0C50:00 18D1:5028"
#define CLONE_NAME     TOUCHPAD_NAME " (eve alt-click)" /* still matches libinput's quirk */
#define BUTTON_NAME    "eve alt-click right button"
#define MAX_KEYBOARDS  16
#define RESCAN_SECONDS 5

#define LONG_BITS     (8 * sizeof(long))
#define NLONGS(n)     (((n) + LONG_BITS - 1) / LONG_BITS)
#define TEST_BIT(b,a) (((a)[(b) / LONG_BITS] >> ((b) % LONG_BITS)) & 1UL)

static volatile sig_atomic_t stop;
static int keyboards[MAX_KEYBOARDS];
static int nkeyboards;
static time_t scanned_at;

static void say(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
}

static time_t now(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec;
}

/* Calls fn(fd, name) for each /dev/input/event* device; fn returns 1 to keep fd open. */
static void each_device(int (*fn)(int fd, const char *name, void *arg), void *arg)
{
    DIR *dir = opendir("/dev/input");
    struct dirent *de;
    char path[300], name[256];

    if (!dir)
        return;
    while ((de = readdir(dir))) {
        if (strncmp(de->d_name, "event", 5) != 0)
            continue;
        snprintf(path, sizeof path, "/dev/input/%s", de->d_name);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0)
            continue;
        name[0] = '\0';
        ioctl(fd, EVIOCGNAME(sizeof name), name);
        if (!fn(fd, name, arg))
            close(fd);
    }
    closedir(dir);
}

static int match_touchpad(int fd, const char *name, void *arg)
{
    int *out = arg;
    if (*out < 0 && strcmp(name, TOUCHPAD_NAME) == 0) {
        *out = fd;
        return 1;
    }
    return 0;
}

/* A keyboard: has Alt and letter keys. */
static int match_keyboard(int fd, const char *name, void *arg)
{
    unsigned long keys[NLONGS(KEY_CNT)] = {0};
    (void)name; (void)arg;
    if (nkeyboards >= MAX_KEYBOARDS)
        return 0;
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys) < 0)
        return 0;
    if (!TEST_BIT(KEY_LEFTALT, keys) || !TEST_BIT(KEY_A, keys))
        return 0;
    keyboards[nkeyboards++] = fd;
    return 1;
}

static void rescan_keyboards(void)
{
    for (int i = 0; i < nkeyboards; i++)
        close(keyboards[i]);
    nkeyboards = 0;
    each_device(match_keyboard, NULL);
    scanned_at = now();
}

/* Asks every keyboard's kernel key state at the moment of the press: nothing
 * to read or keep in sync. External keyboards are picked up by the rescan. */
static int alt_held(void)
{
    if (now() - scanned_at > RESCAN_SECONDS)
        rescan_keyboards();
    for (int i = 0; i < nkeyboards; i++) {
        unsigned long state[NLONGS(KEY_CNT)] = {0};
        if (ioctl(keyboards[i], EVIOCGKEY(sizeof state), state) < 0) {
            scanned_at = 0; /* device gone: rescan next time */
            continue;
        }
        if (TEST_BIT(KEY_LEFTALT, state) || TEST_BIT(KEY_RIGHTALT, state))
            return 1;
    }
    return 0;
}

static int type_max(int type)
{
    switch (type) {
    case EV_KEY: return KEY_MAX;
    case EV_REL: return REL_MAX;
    case EV_ABS: return ABS_MAX;
    case EV_MSC: return MSC_MAX;
    case EV_SW:  return SW_MAX;
    case EV_LED: return LED_MAX;
    default:     return -1;
    }
}

static int set_code(int u, int pad, int type, int code)
{
    switch (type) {
    case EV_KEY: return ioctl(u, UI_SET_KEYBIT, code);
    case EV_REL: return ioctl(u, UI_SET_RELBIT, code);
    case EV_MSC: return ioctl(u, UI_SET_MSCBIT, code);
    case EV_SW:  return ioctl(u, UI_SET_SWBIT, code);
    case EV_LED: return ioctl(u, UI_SET_LEDBIT, code);
    case EV_ABS: {
        struct uinput_abs_setup abs = { .code = code };
        if (ioctl(u, UI_SET_ABSBIT, code) < 0 ||
            ioctl(pad, EVIOCGABS(code), &abs.absinfo) < 0)
            return -1;
        return ioctl(u, UI_ABS_SETUP, &abs); /* copies range and resolution */
    }
    }
    return 0;
}

/* An exact virtual copy of the touchpad: same event codes, axes (with their
 * physical resolution), properties, ids and phys. */
static int make_clone(int pad)
{
    unsigned long evbits[NLONGS(EV_CNT)] = {0};
    unsigned long props[NLONGS(INPUT_PROP_CNT)] = {0};
    struct uinput_setup setup = {0};
    char phys[256] = "";
    int u = open("/dev/uinput", O_WRONLY | O_CLOEXEC);

    if (u < 0)
        return -1;
    ioctl(pad, EVIOCGBIT(0, sizeof evbits), evbits);
    for (int type = 1; type < EV_CNT; type++) {
        unsigned long bits[NLONGS(KEY_CNT)] = {0};
        int max = type_max(type);
        if (!TEST_BIT(type, evbits) || max < 0)
            continue;
        if (ioctl(u, UI_SET_EVBIT, type) < 0 ||
            ioctl(pad, EVIOCGBIT(type, sizeof bits), bits) < 0)
            goto fail;
        for (int code = 0; code <= max; code++)
            if (TEST_BIT(code, bits) && set_code(u, pad, type, code) < 0)
                goto fail;
    }
    ioctl(pad, EVIOCGPROP(sizeof props), props);
    for (int p = 0; p < INPUT_PROP_CNT; p++)
        if (TEST_BIT(p, props))
            ioctl(u, UI_SET_PROPBIT, p);
    if (ioctl(pad, EVIOCGPHYS(sizeof phys), phys) >= 0 && phys[0])
        ioctl(u, UI_SET_PHYS, phys);
    ioctl(pad, EVIOCGID, &setup.id);
    snprintf(setup.name, UINPUT_MAX_NAME_SIZE, "%s", CLONE_NAME);
    if (ioctl(u, UI_DEV_SETUP, &setup) < 0 || ioctl(u, UI_DEV_CREATE) < 0)
        goto fail;
    return u;
fail:
    close(u);
    return -1;
}

static int make_button(void)
{
    struct uinput_setup setup = { .id = { .bustype = BUS_VIRTUAL } };
    int u = open("/dev/uinput", O_WRONLY | O_CLOEXEC);

    if (u < 0)
        return -1;
    ioctl(u, UI_SET_EVBIT, EV_KEY);
    ioctl(u, UI_SET_KEYBIT, BTN_LEFT);
    ioctl(u, UI_SET_KEYBIT, BTN_RIGHT);
    ioctl(u, UI_SET_KEYBIT, BTN_MIDDLE);
    ioctl(u, UI_SET_EVBIT, EV_REL);
    ioctl(u, UI_SET_RELBIT, REL_X);
    ioctl(u, UI_SET_RELBIT, REL_Y);
    snprintf(setup.name, UINPUT_MAX_NAME_SIZE, "%s", BUTTON_NAME);
    if (ioctl(u, UI_DEV_SETUP, &setup) < 0 || ioctl(u, UI_DEV_CREATE) < 0) {
        close(u);
        return -1;
    }
    return u;
}

static void right_button(int u, int down)
{
    struct input_event ev[2] = {
        { .type = EV_KEY, .code = BTN_RIGHT,  .value = down },
        { .type = EV_SYN, .code = SYN_REPORT, .value = 0 },
    };
    if (write(u, ev, sizeof ev) < 0)
        say("could not send right button: %s", strerror(errno));
}

static void on_signal(int sig)
{
    (void)sig;
    stop = 1;
}

int main(void)
{
    struct sigaction sa = { .sa_handler = on_signal }; /* no SA_RESTART: read() returns EINTR */
    struct input_event ev;
    int pad = -1, clone, button, converted = 0, waited = 0, status = 0;

    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    while (!stop) {
        each_device(match_touchpad, &pad);
        if (pad >= 0)
            break;
        if (waited++ == 0)
            say("waiting for touchpad '%s'...", TOUCHPAD_NAME);
        sleep(1);
    }
    if (stop)
        return 0;

    clone = make_clone(pad);
    button = make_button();
    if (clone < 0 || button < 0) {
        say("could not create the virtual devices: %s", strerror(errno));
        return 1;
    }
    rescan_keyboards();
    usleep(200 * 1000); /* let udev and GNOME pick up the copy before switching over */
    if (ioctl(pad, EVIOCGRAB, 1) < 0) {
        say("could not take the touchpad: %s", strerror(errno));
        return 1;
    }
    say("running: Alt + press on the touchpad = right-click (%d keyboard(s))", nkeyboards);

    while (!stop) {
        ssize_t n = read(pad, &ev, sizeof ev);
        if (n != (ssize_t)sizeof ev) {
            if (n < 0 && errno == EINTR)
                continue;
            /* Typically the touchpad re-enumerated (suspend/resume): exit so
             * systemd restarts us on the new device node. */
            say("touchpad lost (%s); exiting so systemd restarts the service",
                n < 0 ? strerror(errno) : "short read");
            status = 1;
            break;
        }
        if (ev.type == EV_KEY && ev.code == BTN_LEFT) {
            if (ev.value == 1 && alt_held()) {
                converted = 1;
                right_button(button, 1);
                continue;
            }
            if (ev.value == 0 && converted) {
                converted = 0;
                right_button(button, 0);
                continue;
            }
        }
        if (write(clone, &ev, sizeof ev) < 0)
            say("could not forward an event: %s", strerror(errno));
    }

    if (converted)
        right_button(button, 0);
    ioctl(pad, EVIOCGRAB, 0);
    ioctl(clone, UI_DEV_DESTROY);
    ioctl(button, UI_DEV_DESTROY);
    return status;
}
