import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/register_patient_models.dart';
import '../utils/patient_register_utils.dart';
import 'firebase_service.dart';

/// How the Patient Register search box should interpret its text.
enum RegisterSearchMode { cardNumber, name }

/// Result of a batch import.
class RegisterImportResult {
  final int imported;
  final int skippedDuplicates;
  final int skippedInvalid;

  const RegisterImportResult({
    required this.imported,
    required this.skippedDuplicates,
    required this.skippedInvalid,
  });
}

/// Firestore access for the `patient_register` collection.
///
/// Searches combine registerYear with card/name filters. See
/// firestore.indexes.json. A read-only legacy fallback includes documents
/// without registerYear until they are edited with a year.
class PatientRegisterService {
  static FirebaseFirestore get _firestore => FirebaseService.firestore;

  static CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection(RegisterPatient.collection);

  static const int _maxResults = 50;

  static List<RegisterPatient> _fromSnapshot(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) {
    return snapshot.docs
        .map((doc) => RegisterPatient.fromJson(doc.data(), doc.id))
        .toList();
  }

  /// Card number is required and must be valid; throws [StateError] if not.
  static void _checkCardNumber(String cardNumber) {
    final error = validateCardNumber(cardNumber);
    if (error != null) throw StateError(error);
  }

  /// Creates a register record. Throws [StateError] if the card number is
  /// already used by another patient.
  static Future<String> createPatient(RegisterPatient patient) async {
    _checkCardNumber(patient.cardNumber);
    final existing = await findByCardNumber(
      patient.cardNumber,
      year: patient.registerYear,
    );
    if (existing != null) {
      throw StateError(
        'Card number ${patient.cardNumber} in ${patient.registerYear} already belongs to ${existing.name}',
      );
    }
    try {
      final data = patient.toJson();
      data['createdAt'] = FieldValue.serverTimestamp();
      final ref = await _collection.add(data);
      return ref.id;
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.create,
        RegisterPatient.collection,
      );
      rethrow;
    }
  }

  /// Updates an existing record (search fields are rebuilt from the new values).
  static Future<void> updatePatient(RegisterPatient patient) async {
    _checkCardNumber(patient.cardNumber);
    final existing = await findByCardNumber(
      patient.cardNumber,
      year: patient.registerYear,
    );
    if (existing != null && existing.id != patient.id) {
      throw StateError(
        'Card number ${patient.cardNumber} in ${patient.registerYear} already belongs to ${existing.name}',
      );
    }
    try {
      final data = patient.toJson();
      data.remove('createdAt');
      data.remove('createdBy');
      data['updatedAt'] = FieldValue.serverTimestamp();
      await _collection.doc(patient.id).update(data);
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.update,
        '${RegisterPatient.collection}/${patient.id}',
      );
    }
  }

  static Future<RegisterPatient?> getPatient(String id) async {
    try {
      final doc = await _collection.doc(id).get();
      if (!doc.exists) return null;
      return RegisterPatient.fromJson(doc.data()!, doc.id);
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.get,
        '${RegisterPatient.collection}/$id',
      );
      return null;
    }
  }

  static Future<RegisterPatient?> findByCardNumber(
    String cardNumber, {
    int? year,
  }) async {
    final normalized = normalizeCardNumber(cardNumber);
    if (normalized.isEmpty) return null;
    final candidates = await _cardCandidates(
      normalized.substring(0, 1),
      year: year ?? DateTime.now().year,
    );
    final matches = candidates.where(
      (p) => p.cardNumberNormalized == normalized,
    );
    return matches.isEmpty ? null : matches.first;
  }

  /// Query by letter rather than the numeric prefix: legacy documents may
  /// store H001 while newer ones store H1. Both are normalized again on read.
  /// No limit is applied until after normalization and year filtering.
  static Future<List<RegisterPatient>> _cardCandidates(
    String letter, {
    int? year,
  }) => _queryForYear(
    _collection.orderBy('cardNumberNormalized').startAt([letter]).endAt([
      '$letter\uf8ff',
    ]),
    year,
  );

  /// Returns existing year/card keys, including old zero-padded stored keys.
  static Future<Set<String>> existingCardNumbers(
    Iterable<RegisterPatient> patients,
  ) async {
    final requested = patients.map((p) => p.cardKey).toSet();
    final letters = patients
        .map((p) => p.cardNumberNormalized)
        .where((card) => card.isNotEmpty)
        .map((card) => card.substring(0, 1))
        .toSet();
    final found = <String>{};
    for (final letter in letters) {
      for (final patient in await _cardCandidates(letter)) {
        if (requested.contains(patient.cardKey)) found.add(patient.cardKey);
      }
    }
    return found;
  }

  static List<RegisterPatient> filterByYear(
    Iterable<RegisterPatient> patients,
    int? year,
  ) =>
      patients.where((p) => matchesRegisterYear(p.registerYear, year)).toList();

  static List<int>? _cachedYears;

  /// Register years present in the data, newest first.
  ///
  /// This used to download the entire register just to list its years,
  /// and the search screen waited for it before showing any names.
  /// Now it walks the registerYear index one document per distinct
  /// year (a handful of reads), caches the result for the app session,
  /// and only falls back to a full read if that walk fails. Legacy
  /// documents without registerYear contribute their derived year via
  /// the current year already being included; call with
  /// [forceRefresh] after an import that may add a new year.
  static Future<List<int>> availableYears({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedYears != null) return _cachedYears!;
    final years = <int>{DateTime.now().year};
    try {
      int? cursor;
      while (true) {
        var query = _collection.orderBy('registerYear', descending: true);
        if (cursor != null) query = query.where('registerYear', isLessThan: cursor);
        final snapshot = await query.limit(1).get();
        if (snapshot.docs.isEmpty) break;
        final year = (snapshot.docs.first.data()['registerYear'] as num?)
            ?.toInt();
        if (year == null) break;
        years.add(year);
        cursor = year;
        if (years.length > 50) break; // sanity bound
      }
      // Legacy documents have no registerYear; their year derives from
      // visit/creation dates. Cover that span with two single-document
      // reads instead of scanning every legacy record.
      final bounds = await Future.wait([
        _collection.orderBy('createdAt').limit(1).get(),
        _collection.orderBy('createdAt', descending: true).limit(1).get(),
      ]);
      int? yearOf(QuerySnapshot<Map<String, dynamic>> snap) {
        if (snap.docs.isEmpty) return null;
        final value = snap.docs.first.data()['createdAt'];
        return value is Timestamp ? value.toDate().year : null;
      }

      final first = yearOf(bounds[0]);
      final last = yearOf(bounds[1]);
      if (first != null && last != null && last - first <= 50) {
        for (var y = first; y <= last; y++) {
          years.add(y);
        }
      }
    } catch (_) {
      // Index/permission problem: fall back to the old full read so the
      // year picker still works.
      final snapshot = await _collection.get();
      years.addAll(_fromSnapshot(snapshot).map((p) => p.registerYear));
    }
    return _cachedYears = years.toList()..sort((a, b) => b.compareTo(a));
  }

  static Future<List<RegisterPatient>> _queryForYear(
    Query<Map<String, dynamic>> query,
    int? year, {
    int? limit,
  }) async {
    Query<Map<String, dynamic>> capped(Query<Map<String, dynamic>> q) =>
        limit == null ? q : q.limit(limit);
    if (year == null) return _fromSnapshot(await capped(query).get());
    // Missing fields are not matched by where(null), so the legacy
    // fallback runs the same indexed query without a year and keeps
    // ONLY documents with no registerYear. Both queries run in
    // parallel; they used to run one after the other, doubling the
    // wait on every search.
    final snapshots = await Future.wait([
      capped(query.where('registerYear', isEqualTo: year)).get(),
      capped(query).get(),
    ]);
    final scoped = snapshots[0];
    final legacy = snapshots[1];
    final seen = scoped.docs.map((doc) => doc.id).toSet();
    return [
      ..._fromSnapshot(scoped),
      ...legacy.docs
          .where(
            (doc) =>
                doc.data()['registerYear'] == null && !seen.contains(doc.id),
          )
          .map((doc) => RegisterPatient.fromJson(doc.data(), doc.id))
          .where((p) => matchesRegisterYear(p.registerYear, year)),
    ];
  }

  /// Card number search: exact match first, then card numbers that start
  /// with the typed text ("B5" finds B 50 ... B 59).
  static Future<List<RegisterPatient>> searchByCardNumber(
    String query, {
    int? year,
  }) async {
    final normalized = normalizeCardNumber(query);
    if (normalized.isEmpty) return [];
    try {
      // Prefix queries on the typed card number (plus zero-padded
      // legacy variants like B05/B005), instead of downloading every
      // card that starts with the same letter.
      final letter = normalized.substring(0, 1);
      final digits = normalized.substring(1);
      final prefixes = <String>{
        normalized,
        if (digits.isNotEmpty) '${letter}0$digits',
        if (digits.isNotEmpty) '${letter}00$digits',
      };
      final candidateLists = await Future.wait(
        prefixes.map(
          (prefix) => _queryForYear(
            _collection
                .orderBy('cardNumberNormalized')
                .startAt([prefix]).endAt(['$prefix\uf8ff']),
            year,
            limit: _maxResults * 2,
          ),
        ),
      );
      final byId = <String, RegisterPatient>{};
      for (final list in candidateLists) {
        for (final patient in list) {
          byId[patient.id] = patient;
        }
      }
      final candidates = byId.values.toList();
      return filterByCardNumber(
        candidates,
        query,
        year: year,
      ).take(_maxResults).toList();
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.list,
        RegisterPatient.collection,
      );
      rethrow;
    }
  }

  /// Shared client-side matching also handles legacy zero-padded fields.
  /// Preserves the written card for display and ranks exact identities first.
  static List<RegisterPatient> filterByCardNumber(
    Iterable<RegisterPatient> patients,
    String query, {
    int? year,
  }) {
    final normalized = normalizeCardNumber(query);
    if (normalized.isEmpty) return [];
    final results = filterByYear(
      patients,
      year,
    ).where((p) => p.cardNumberNormalized.startsWith(normalized)).toList();
    results.sort((a, b) {
      final aExact = a.cardNumberNormalized == normalized ? 0 : 1;
      final bExact = b.cardNumberNormalized == normalized ? 0 : 1;
      if (aExact != bExact) return aExact - bExact;
      return _compareCards(a.cardNumberNormalized, b.cardNumberNormalized);
    });
    return results;
  }

  /// Name search: case-insensitive, matches the start of any part of the
  /// name. Every typed word must match ("jane do" finds "Jane Doe").
  static Future<List<RegisterPatient>> searchByName(
    String query, {
    int? year,
  }) async {
    final words = nameWords(query);
    if (words.isEmpty) return [];
    // Query on the longest word (most selective), filter the rest locally.
    final key = words.reduce((a, b) => b.length > a.length ? b : a);
    try {
      final results =
          (await _queryForYear(
              _collection.where('nameSearchKeys', arrayContains: key),
              year,
              // Cap the download: a common name part can match hundreds
              // of records, but the screen only ever shows _maxResults.
              limit: _maxResults * 2,
            )).where((p) => nameMatchesQuery(p.name, query)).toList()
            ..sort((a, b) => a.nameLower.compareTo(b.nameLower));
      return results.take(_maxResults).toList();
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.list,
        RegisterPatient.collection,
      );
      rethrow;
    }
  }

  static Future<List<RegisterPatient>> search(
    String text,
    RegisterSearchMode mode, {
    int? year,
  }) async {
    switch (mode) {
      case RegisterSearchMode.cardNumber:
        return searchByCardNumber(text, year: year);
      case RegisterSearchMode.name:
        return searchByName(text, year: year);
    }
  }

  /// Most recently added register records, for the screen's default list.
  static Future<List<RegisterPatient>> recentPatients({
    int limit = 30,
    int? year,
  }) async {
    // Newest first straight from the index, downloading only [limit]
    // documents. This used to download the whole register (twice,
    // via the year fallback) and sort it on the phone.
    try {
      var query = _collection.orderBy('createdAt', descending: true);
      if (year != null) {
        query = _collection
            .where('registerYear', isEqualTo: year)
            .orderBy('createdAt', descending: true);
      }
      final snapshot = await query.limit(limit).get();
      final results = _fromSnapshot(snapshot);
      if (results.isNotEmpty) return results;
    } catch (_) {
      // Missing composite index or legacy documents without createdAt:
      // fall through to the full scan below.
    }
    final results = await _queryForYear(_collection, year);
    results.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return results.take(limit).toList();
  }

  /// One-off migration: stores registerYear on old records that lack it,
  /// using the same year the app already shows for them. Safe to run
  /// again. Returns how many were updated and how many were skipped
  /// because they have nothing to work the year out from.
  static Future<({int updated, int skipped})> backfillRegisterYears() async {
    final snapshot = await _collection.get(
      const GetOptions(source: Source.server),
    );
    final pending =
        <(DocumentReference<Map<String, dynamic>>, int)>[];
    var skipped = 0;
    for (final doc in snapshot.docs) {
      final data = doc.data();
      if (data['registerYear'] is int) continue;
      if (data['registerYear'] == null &&
          data['year'] == null &&
          data['visitDate'] == null &&
          data['createdAt'] == null) {
        skipped++;
        continue;
      }
      final year = RegisterPatient.fromJson(data, doc.id).registerYear;
      pending.add((doc.reference, year));
    }
    for (var i = 0; i < pending.length; i += 400) {
      final batch = _collection.firestore.batch();
      for (final (ref, year) in pending.skip(i).take(400)) {
        batch.update(ref, {'registerYear': year});
      }
      await batch.commit();
    }
    _cachedYears = null;
    return (updated: pending.length, skipped: skipped);
  }

  static Future<int> countPatients() async {
    try {
      final aggregate = await _collection.count().get();
      return aggregate.count ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Writes many register records, skipping any whose card number already
  /// exists in Firestore or earlier in [patients]. Uses batched writes of
  /// up to 400 documents.
  static Future<RegisterImportResult> importPatients(
    List<RegisterPatient> patients, {
    String? createdBy,
  }) async {
    final existing = await existingCardNumbers(patients);
    final seen = <String>{...existing};
    final toWrite = <RegisterPatient>[];
    var duplicates = 0;
    var invalid = 0;
    for (final p in patients) {
      final key = p.cardKey;
      if (validateCardNumber(p.cardNumber) != null || p.name.trim().isEmpty) {
        invalid++;
        continue;
      }
      if (seen.contains(key)) {
        duplicates++;
        continue;
      }
      seen.add(key);
      toWrite.add(p);
    }

    try {
      for (var i = 0; i < toWrite.length; i += 400) {
        final batch = _firestore.batch();
        final end = i + 400 > toWrite.length ? toWrite.length : i + 400;
        for (final p in toWrite.sublist(i, end)) {
          final data = p.toJson();
          data['createdAt'] = FieldValue.serverTimestamp();
          if (createdBy != null) data['createdBy'] = createdBy;
          data['importedAt'] = FieldValue.serverTimestamp();
          batch.set(_collection.doc(), data);
        }
        await batch.commit();
      }
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.write,
        RegisterPatient.collection,
      );
    }

    return RegisterImportResult(
      imported: toWrite.length,
      skippedDuplicates: duplicates,
      skippedInvalid: invalid,
    );
  }

  /// Orders "B9" before "B10" (letters, then number).
  static int _compareCards(String a, String b) {
    final re = RegExp(r'^([A-Z]*)(\d*)(.*)$');
    final ma = re.firstMatch(a)!;
    final mb = re.firstMatch(b)!;
    final prefix = ma.group(1)!.compareTo(mb.group(1)!);
    if (prefix != 0) return prefix;
    final na = int.tryParse(ma.group(2)!) ?? 0;
    final nb = int.tryParse(mb.group(2)!) ?? 0;
    if (na != nb) return na.compareTo(nb);
    return a.compareTo(b);
  }
}
