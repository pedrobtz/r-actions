# Fails only when PRTESTS_FAIL is set, to test that a failure fails the step.
test_that("fails on request", expect_false(nzchar(Sys.getenv("PRTESTS_FAIL"))))
