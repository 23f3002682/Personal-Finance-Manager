import '../domain/models.dart';

/// A seeded category. Ids are stable so rules and tests can refer to them.
typedef DefaultCategory = ({
  String id,
  String name,
  CategoryType type,
  String? parentId,
});

DefaultCategory _expense(String id, String name, [String? parentId]) =>
    (id: id, name: name, type: CategoryType.expense, parentId: parentId);

DefaultCategory _income(String id, String name) =>
    (id: id, name: name, type: CategoryType.income, parentId: null);

/// India-oriented defaults. Parents come before their children (foreign key).
final List<DefaultCategory> defaultCategories = List.unmodifiable([
  _expense('food', 'Food & dining'),
  _expense('food_delivery', 'Food delivery', 'food'),
  _expense('restaurants', 'Restaurants & cafés', 'food'),
  _expense('groceries', 'Groceries'),
  _expense('housing', 'Housing'),
  _expense('rent', 'Rent', 'housing'),
  _expense('maintenance', 'Maintenance & repairs', 'housing'),
  _expense('household_help', 'Household help', 'housing'),
  _expense('utilities', 'Utilities'),
  _expense('electricity', 'Electricity', 'utilities'),
  _expense('mobile_internet', 'Mobile & internet', 'utilities'),
  _expense('gas_water', 'Gas & water', 'utilities'),
  _expense('transport', 'Transport'),
  _expense('fuel', 'Fuel', 'transport'),
  _expense('cabs', 'Cabs & autos', 'transport'),
  _expense('public_transport', 'Public transport', 'transport'),
  _expense('vehicle_service', 'Vehicle service', 'transport'),
  _expense('shopping', 'Shopping'),
  _expense('clothing', 'Clothing', 'shopping'),
  _expense('electronics', 'Electronics', 'shopping'),
  _expense('home_goods', 'Home & kitchen', 'shopping'),
  _expense('health', 'Health'),
  _expense('medicines', 'Medicines', 'health'),
  _expense('doctor', 'Doctor & tests', 'health'),
  _expense('insurance', 'Insurance'),
  _expense('health_insurance', 'Health insurance', 'insurance'),
  _expense('life_insurance', 'Life insurance', 'insurance'),
  _expense('vehicle_insurance', 'Vehicle insurance', 'insurance'),
  _expense('education', 'Education'),
  _expense('school_fees', 'School & college fees', 'education'),
  _expense('courses', 'Courses & books', 'education'),
  _expense('entertainment', 'Entertainment'),
  _expense('subscriptions', 'Subscriptions & OTT', 'entertainment'),
  _expense('outings', 'Movies & outings', 'entertainment'),
  _expense('travel', 'Travel'),
  _expense('personal_care', 'Personal care'),
  _expense('family', 'Family & kids'),
  _expense('gifts_donations', 'Gifts & donations'),
  _expense('loan_interest', 'Loan interest'),
  _expense('taxes', 'Taxes'),
  _expense('fees_charges', 'Bank fees & charges'),
  _expense('cash_spending', 'Cash spending'),
  _expense('other', 'Other'),
  _income('salary', 'Salary'),
  _income('bonus', 'Bonus'),
  _income('interest_income', 'Interest'),
  _income('dividends', 'Dividends'),
  _income('rental_income', 'Rent received'),
  _income('business_income', 'Freelance & business'),
  _income('cashback', 'Cashback & rewards'),
  _income('gifts_received', 'Gifts received'),
  _income('other_income', 'Other income'),
]);
