/// Phase E tuning constants in one place (design §14 #11). Pure Dart.
library;

/// A nav/price value is stale when more than this many Mon–Fri days lie after its price date.
const int staleBusinessDays = 5;

/// A manual valuation is stale when it is more than this many days old.
const int manualStaleDays = 400;

/// Day-to-day price move flagged for the user, in basis points (used by the price refresh card).
const int priceMoveFlagBp = 2000;
