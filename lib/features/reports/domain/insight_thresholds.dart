/// Every threshold of the monthly insight rules (design §6.6, D-067 a).
///
/// The human tunes these after two real months (D-061 (7)). Budget near/over
/// use `budgetWarningPercent` in `budgets/domain/budget_status.dart`; it is
/// not duplicated here.
library;

/// Category change: at least ₹2,000 … (D-061 (7)).
const int categoryChangeMinPaise = 200000;

/// … and at least 25% of the previous average.
const int categoryChangeMinBp = 2500;

/// Months averaged for the category and savings-rate rules.
const int insightAverageMonths = 3;

/// New merchant: spending this month of at least ₹1,000.
const int newMerchantMinPaise = 100000;

/// Large transaction: at least ₹10,000 …
const int largeTransactionMinPaise = 1000000;

/// … and at least 3 × the median of its category …
const int largeTransactionMedianMultiple = 3;

/// … over the 6 previous months …
const int largeTransactionMedianMonths = 6;

/// … from at least 3 earlier expenses.
const int largeTransactionMinSamples = 3;

/// Savings-rate change of at least 500 bp against the previous average.
const int savingsRateChangeMinBp = 500;

/// At most this many insights are shown.
const int maxInsightsShown = 8;
