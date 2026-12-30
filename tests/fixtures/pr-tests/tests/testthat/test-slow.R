# Past a 1-minute budget on its own, so nothing after it starts.
test_that("slow", { Sys.sleep(65); expect_true(TRUE) })
