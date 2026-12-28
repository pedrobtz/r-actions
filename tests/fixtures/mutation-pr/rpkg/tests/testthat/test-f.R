# Nothing calls clamp() at x == hi, so `x > hi` -> `x >= hi` survives.
test_that("clamp() caps x at hi", {
  expect_equal(suppressMessages(clamp(10, 5)), 5)
  expect_equal(clamp(1, 5), 1)
})

test_that("check() doubles numbers and refuses the rest", {
  expect_equal(check(2), 4)
  expect_error(check("a"))
})
