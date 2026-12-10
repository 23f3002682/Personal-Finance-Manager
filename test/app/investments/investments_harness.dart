import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/investments/investments_providers.dart';
import 'package:expense_manager/app/investments/investments_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_plan.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_price_feed.dart';
import '../phase_d/phase_d_harness.dart' show openTab;

export '../phase_d/phase_d_harness.dart' show openTab, pick, tapIt;

// Synthetic ISINs only.
const String isinFund = 'INF100000011';
const String isinFund2 = 'INF100000029';

/// Today in every investments widget test (a Tuesday).
final LocalDate investmentsToday = LocalDate(2026, 11, 17);

/// Scripted answers of one fake feed. `latest` is a file list or a
/// [PriceFeedException]; back-fill calls answer `notFound` unless scripted
/// in [history].
final class FeedScript {
  Object? latest;
  final Map<LocalDate, Object> history = {};

  /// When set, every call waits for it before answering.
  Completer<void>? gate;

  Future<List<PriceFile>> respond(FakePriceFeedCall call) async {
    final gate = this.gate;
    if (gate != null) await gate.future;
    final Object? answer = call.method == 'latest'
        ? latest
        : history[call.date] ??
              const PriceFeedException(PriceFeedError.notFound);
    if (answer is PriceFeedException) throw answer;
    if (answer is List<PriceFile>) return answer;
    throw StateError('Unscripted feed call.');
  }
}

/// A one-file AMFI answer with one row per `(isin, date, price)`.
List<PriceFile> amfiFiles(List<(String, LocalDate, String)> rows) => [
  PriceFile(
    source: PriceSource.amfi,
    kind: PriceFileKind.amfiLatest,
    rows: [
      for (final (isin, date, price) in rows)
        PriceRow(isin: isin, date: date, price: UnitPrice.tryParse(price)!),
    ],
    dataLines: rows.length,
    parsedLines: rows.length,
    naLines: 0,
    ambiguousLines: 0,
  ),
];

/// In-memory app with the real investment services, a fixed clock and fake
/// price feeds (no test ever touches the network).
final class InvestmentsHarness {
  InvestmentsHarness._(this.directory, this.db, this.clock, this.services)
    : investments = InvestmentRepository(
        database: db,
        clock: clock,
        ids: SequentialIdGenerator(prefix: 'seed'),
      ),
      prices = PriceRepository(db);

  final Directory directory;
  final AppDatabase db;
  final FixedClock clock;
  final AppServices services;
  final InvestmentRepository investments;
  final PriceRepository prices;
  final IdGenerator _importIds = SequentialIdGenerator(prefix: 'imp');
  final FeedScript amfi = FeedScript();
  final FeedScript exchange = FeedScript();
  late final FakePriceFeed amfiFeed = FakePriceFeed(
    feedId: amfiFeedId,
    respond: amfi.respond,
  );
  late final FakePriceFeed exchangeFeed = FakePriceFeed(
    feedId: exchangeFeedId,
    respond: exchange.respond,
  );

  /// Builds the app on a temp folder; call from `setUp`.
  static Future<InvestmentsHarness> create() async {
    final directory = await Directory.systemTemp.createTemp('investments-ui-');
    final db = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(
      DateTime.utc(2026, 11, 17, 9),
      today: investmentsToday,
    );
    final ids = SequentialIdGenerator(prefix: 'app');
    final files = EncryptedFileStore(
      directory: Directory('${directory.path}/receipts'),
      keyStore: InMemoryKeyStore(),
    );
    await files.initialize();
    final personal = PersonalRepository(database: db, clock: clock, ids: ids);
    final categories = CategoryRepository(database: db, clock: clock, ids: ids);
    await categories.seedCategories();
    await seedInstrumentCategories(db);
    final services = AppServices(
      database: db,
      encryptedFiles: files,
      personal: personal,
      categories: categories,
      attachments: AttachmentService(
        database: db,
        files: files,
        clock: clock,
        ids: ids,
      ),
      settings: SettingsRepository(db),
      backups: BackupService(database: db, files: files),
      clock: clock,
      platformFiles: AppFiles(),
      secrets: InMemorySecretStore(),
    );
    return InvestmentsHarness._(directory, db, clock, services);
  }

  Future<void> dispose() async {
    await db.close();
    await directory.delete(recursive: true);
  }

  /// A unit-valued instrument in `equity_mf`.
  Future<Instrument> fund({
    String name = 'Synthetic fund',
    String? isin = isinFund,
  }) => investments.createInstrument(
    categoryId: 'equity_mf',
    name: name,
    isin: isin,
    valuationMethod: ValuationMethod.nav,
  );

  /// A holding of [instrument] with 10 units bought for ₹1,000.00 on
  /// [boughtOn] and no transaction price.
  Future<Holding> holdTenUnits(
    Instrument instrument, {
    LocalDate? boughtOn,
    String accountRef = '',
  }) async {
    final opened = boughtOn ?? LocalDate(2026, 11, 2);
    final holding = await investments.createHolding(
      instrumentId: instrument.id,
      accountRef: accountRef,
      openedOn: opened,
    );
    await investments.addTransaction(
      holdingId: holding.id,
      date: opened,
      type: InvestmentTxnType.buy,
      units: Units.tryParse('10'),
      amount: const Money(100000),
    );
    return holding;
  }

  /// An instrument of [categoryId] valued by [method] (no codes).
  Future<Instrument> instrumentOf(
    String categoryId,
    ValuationMethod method, {
    required String name,
  }) => investments.createInstrument(
    categoryId: categoryId,
    name: name,
    valuationMethod: method,
  );

  /// A PPF-style `manual` holding with one ₹50,000.00 `buy`.
  Future<Holding> ppfHolding({String name = 'Synthetic PPF'}) async {
    final ppf = await instrumentOf('ppf', ValuationMethod.manual, name: name);
    final holding = await investments.createHolding(
      instrumentId: ppf.id,
      accountRef: '',
      openedOn: LocalDate(2026, 4, 1),
    );
    await investments.addTransaction(
      holdingId: holding.id,
      date: LocalDate(2026, 4, 1),
      type: InvestmentTxnType.buy,
      amount: const Money(5000000),
    );
    return holding;
  }

  Future<void> storePrice(
    Instrument instrument,
    LocalDate date,
    String price,
  ) => prices.upsertFeedPrice(
    instrumentId: instrument.id,
    date: date,
    price: UnitPrice.tryParse(price)!,
    source: PriceSource.amfi,
  );

  /// The app wrapped in a scope with the real services, test ids and fakes.
  Widget app(Widget home) => ProviderScope(
    overrides: [
      servicesProvider.overrideWith((ref) async => services),
      investmentIdsProvider.overrideWithValue(
        SequentialIdGenerator(prefix: 'ui'),
      ),
      investmentPriceFeedsProvider.overrideWithValue(
        (clock) => [amfiFeed, exchangeFeed],
      ),
    ],
    child: MaterialApp(home: home),
  );

  /// Shows [InvestmentsScreen] at [size] and opens [tab] when given.
  Future<void> pumpScreen(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    String? tab,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(const InvestmentsScreen()));
    await tester.pumpAndSettle();
    if (tab != null) await openTab(tester, tab);
  }

  /// Shows the Holdings tab and opens the detail of the holding named [name].
  Future<void> openDetail(
    WidgetTester tester,
    String name, {
    Size size = const Size(800, 1600),
  }) async {
    await pumpScreen(tester, size: size);
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
  }

  /// Creates a synthetic bank account opened on 2026-01-01.
  Future<Account> bankAccount({String name = 'Synthetic bank'}) =>
      services.personal.createAccount(
        name: name,
        type: AccountType.bank,
        openingDate: LocalDate(2026, 1, 1),
      );

  /// Adds a manual `investment` ledger entry on [bank].
  Future<LedgerTransaction> investmentEntry(
    Account bank,
    LocalDate date,
    Money amount, {
    EntryDirection direction = EntryDirection.debit,
    String narration = 'SIP SYNTHETIC',
  }) => services.personal.addManual(
    accountId: bank.id,
    date: date,
    amount: amount,
    direction: direction,
    kind: TransactionKind.investment,
    narration: narration,
  );

  /// Imports one `unclassified` entry in a committed batch and returns its id.
  Future<String> importUnclassified(
    Account bank,
    LocalDate date,
    Money amount, {
    EntryDirection direction = EntryDirection.debit,
    String narration = 'NACH SYNTHETIC',
  }) async {
    await (db.update(db.accounts)..where((t) => t.id.equals(bank.id))).write(
      const AccountsCompanion(tracking: Value('statement')),
    );
    final writer = ImportedLedgerWriter(db, clock: clock, ids: _importIds);
    final batchId = _importIds.newId();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: batchId,
            accountId: bank.id,
            fileHash: 'hash-$batchId',
            createdAt: clock.nowUtc().toIso8601String(),
          ),
        );
    final entry = await writer.insertImported(
      batchId: batchId,
      accountId: bank.id,
      date: date,
      amount: amount,
      direction: direction,
      narration: narration,
    );
    await (db.update(
      db.importBatches,
    )..where((t) => t.id.equals(batchId))).write(
      ImportBatchesCompanion(
        status: const Value('committed'),
        reconcileStatus: const Value('reconciled'),
        committedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
    return entry.id;
  }
}
