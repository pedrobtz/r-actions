/* Stands in for a vendored library. It has its own PROTECT bug, so that the
   self-test can tell an excluded object from one rchk simply found clean. */
#include <R.h>
#include <Rinternals.h>
SEXP vend_pair(void) {
  SEXP a = Rf_allocVector(INTSXP, 1);   /* not protected */
  SEXP b = Rf_allocVector(INTSXP, 1);   /* may collect a */
  INTEGER(a)[0] = 1; INTEGER(b)[0] = 2;
  SEXP out = PROTECT(Rf_allocVector(VECSXP, 2));
  SET_VECTOR_ELT(out, 0, a); SET_VECTOR_ELT(out, 1, b);
  UNPROTECT(1);
  return out;
}
