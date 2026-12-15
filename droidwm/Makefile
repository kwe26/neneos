# nene-droidwm: Wayland (Waydroid) -> X11 window bridge. Needs libwlroots-0.19-dev.
PKGS = wlroots-0.19 wayland-server xkbcommon xcb pixman-1
CFLAGS ?= -O2 -g -Wall -Wextra -Wno-unused-parameter
CFLAGS += $(shell pkg-config --cflags $(PKGS)) -I.
LDLIBS += $(shell pkg-config --libs $(PKGS)) -rdynamic
PROTO = $(shell pkg-config --variable=pkgdatadir wayland-protocols)

nene-droidwm: nene-droidwm.c xdg-shell-protocol.h
	$(CC) $(CFLAGS) -o $@ nene-droidwm.c $(LDLIBS)

xdg-shell-protocol.h:
	wayland-scanner server-header $(PROTO)/stable/xdg-shell/xdg-shell.xml $@

clean:
	rm -f nene-droidwm xdg-shell-protocol.h
.PHONY: clean
