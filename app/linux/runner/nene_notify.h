#ifndef RUNNER_NENE_NOTIFY_H_
#define RUNNER_NENE_NOTIFY_H_

#include <flutter_linux/flutter_linux.h>

// org.freedesktop.Notifications on the session bus: desktop notifications
// from Linux and Android apps, sent to Dart over "nene/notify".
void nene_notify_register(FlView* view);

#endif  // RUNNER_NENE_NOTIFY_H_
