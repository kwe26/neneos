#ifndef RUNNER_NENE_X11_H_
#define RUNNER_NENE_X11_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// NeneLinuxSystem: a minimal X11 window manager living inside the shell.
// It is controlled from Dart over the "nene/x11" method channel and relays
// every top-level X client into a Flutter-drawn NeneOS window.
void nene_x11_register(FlView* view, GtkWindow* window);

#endif  // RUNNER_NENE_X11_H_
