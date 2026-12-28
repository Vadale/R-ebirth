#include <R_ext/Rdynload.h>

void R_init_relm_extendr(DllInfo *dll);
void register_extendr_panic_hook(void);

void R_init_relm(DllInfo *dll) {
    register_extendr_panic_hook();
    // Forward registration to Rust so the linker retains the static library.
    R_init_relm_extendr(dll);
    // Set this last because extendr clears forceSymbols during registration.
    R_forceSymbols(dll, TRUE);
}
