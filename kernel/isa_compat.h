// SPDX-License-Identifier: GPL-3.0-or-later

#pragma once

#include <sys/ucontext.h>

namespace idroid::isa_compat {

void init();
bool emulate(ucontext_t* uc);
// Whether this CPU lacks address authentication, or PACGA: code is rewritten for it.
bool lacks_address_pac();
bool lacks_generic_pac();

}  // namespace idroid::isa_compat
