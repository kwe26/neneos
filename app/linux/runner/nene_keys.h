#ifndef RUNNER_NENE_KEYS_H_
#define RUNNER_NENE_KEYS_H_

#include <flutter_linux/flutter_linux.h>

// Volume, brightness, media and other hardware keys, grabbed on the X root
// window and sent to Dart over the "nene/keys" method channel.
void nene_keys_register(FlView* view);

#endif  // RUNNER_NENE_KEYS_H_
