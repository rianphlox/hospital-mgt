import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/patient_models.dart';
import '../models/inventory_models.dart';
import '../services/firebase_service.dart';
import '../services/notification_service.dart';

class DataService {
  static final FirebaseFirestore _firestore = FirebaseService.firestore;

  // Patient operations
  static Future<void> createPatient(Patient patient) async {
    try {
      await _firestore.collection('patients').add(patient.toJson());
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.create, 'patients');
    }
  }

  static Stream<List<Patient>> getPatients({PatientStatus? status}) {
    Query query = _firestore.collection('patients');

    if (status != null) {
      query = query.where('status', isEqualTo: status.name);
    }

    return query.snapshots().map((snapshot) {
      final patients = snapshot.docs.map((doc) {
        return Patient.fromJson(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
      
      // Sort by createdAt descending on client side to avoid composite index requirement
      patients.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return patients;
    });
  }

  static Future<void> updatePatientStatus(String patientId, PatientStatus status) async {
    try {
      final updates = <String, dynamic>{'status': status.name};
      if (status == PatientStatus.discharged) {
        updates['dischargedAt'] = FieldValue.serverTimestamp();
      }

      await _firestore.collection('patients').doc(patientId).update(updates);
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.update, 'patients');
    }
  }

  static Future<void> dischargePatientWithBilling({
    required String patientId,
    required int finalBillAmount,
    required String adminId,
    required String adminName,
    String? dischargeNotes,
  }) async {
    try {
      WriteBatch batch = _firestore.batch();

      // Update patient status to discharged
      final patientRef = _firestore.collection('patients').doc(patientId);
      batch.update(patientRef, {
        'status': PatientStatus.discharged.name,
        'dischargedAt': FieldValue.serverTimestamp(),
        'finalBillAmount': finalBillAmount,
        'dischargedBy': adminName,
        'dischargedById': adminId,
        'dischargeNotes': dischargeNotes,
      });

      // Create a final bill record
      final billRef = patientRef.collection('bills').doc();
      batch.set(billRef, {
        'type': 'final_discharge',
        'amount': finalBillAmount,
        'description': 'Final discharge bill',
        'createdAt': FieldValue.serverTimestamp(),
        'createdBy': adminName,
        'createdById': adminId,
        'status': 'pending',
        'notes': dischargeNotes,
      });

      await batch.commit();
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.update, 'patients');
    }
  }

  static Future<List<Patient>> getAllPatients() async {
    try {
      final snapshot = await _firestore.collection('patients').get();
      final patients = snapshot.docs.map((doc) {
        return Patient.fromJson(doc.data(), doc.id);
      }).toList();

      // Sort by createdAt descending
      patients.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return patients;
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.list, 'patients');
      return [];
    }
  }

  /// Patients already cached on this device: instant, no network.
  static Future<List<Patient>> getCachedPatients() async {
    try {
      final snapshot = await _firestore
          .collection('patients')
          .get(const GetOptions(source: Source.cache));
      final patients = snapshot.docs
          .map((doc) => Patient.fromJson(doc.data(), doc.id))
          .toList();
      patients.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return patients;
    } catch (_) {
      return [];
    }
  }

  /// Fetch only the named patients (e.g. those with pending
  /// treatments), in parallel, instead of the whole collection.
  static Future<List<Patient>> getPatientsByIds(Iterable<String> ids) async {
    final unique = ids.toSet().toList();
    final patients = <Patient>[];
    for (var i = 0; i < unique.length; i += 20) {
      final docs = await Future.wait(
        unique
            .skip(i)
            .take(20)
            .map((id) => _firestore.collection('patients').doc(id).get()),
      );
      for (final doc in docs) {
        if (doc.exists && doc.data() != null) {
          patients.add(Patient.fromJson(doc.data()!, doc.id));
        }
      }
    }
    return patients;
  }

  static Future<int> calculatePatientTotalBill(String patientId) async {
    try {
      // Get all priced treatments for this patient
      final treatmentsSnapshot = await _firestore
          .collection('patients')
          .doc(patientId)
          .collection('treatments')
          .where('pricingStatus', isEqualTo: 'priced')
          .get();

      int totalAmount = 0;
      for (final doc in treatmentsSnapshot.docs) {
        final treatment = Treatment.fromJson(doc.data(), doc.id);
        totalAmount += treatment.totalCharge;
      }

      return totalAmount;
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.list, 'treatments');
      return 0;
    }
  }

  // Treatment operations
  static Future<void> addTreatment(String patientId, Treatment treatment) async {
    try {
      // Start batch write for atomic operations
      WriteBatch batch = _firestore.batch();

      // Create treatment data with server timestamp
      final data = treatment.toJson();
      data['timestamp'] = FieldValue.serverTimestamp();

      final treatmentRef = _firestore
          .collection('patients')
          .doc(patientId)
          .collection('treatments')
          .doc();

      batch.set(treatmentRef, data);

      // Update inventory for each treatment item
      for (final item in treatment.items) {
        await _updateInventoryForTreatmentItem(
          batch,
          item,
          treatmentRef.id,
          treatment.nurseName,
          treatment.nurseId,
        );
      }

      await batch.commit();

      // 🔔 Send notification after successful treatment logging
      try {
        // Get patient details for notification
        final patientDoc = await _firestore.collection('patients').doc(patientId).get();
        if (patientDoc.exists) {
          final patientData = patientDoc.data() as Map<String, dynamic>;
          final patientName = patientData['name'] as String;

          await NotificationService().notifyTreatmentLogged(
            patientName: patientName,
            nurseName: treatment.nurseName,
            patientId: patientId,
            treatmentId: treatmentRef.id,
            itemCount: treatment.items.length,
          );
        }
      } catch (notificationError) {
        // Don't fail the main operation if notification fails
        print('Failed to send treatment notification: $notificationError');
      }
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.create,
        'patients/$patientId/treatments',
      );
    }
  }

  // Helper function to update inventory when treatment items are used
  static Future<void> _updateInventoryForTreatmentItem(
    WriteBatch batch,
    TreatmentItem treatmentItem,
    String treatmentId,
    String nurseName,
    String nurseId,
  ) async {
    try {
      // Find matching inventory item by name
      final inventoryQuery = await _firestore
          .collection('inventory')
          .where('name', isEqualTo: treatmentItem.name)
          .get();

      if (inventoryQuery.docs.isNotEmpty) {
        final inventoryDoc = inventoryQuery.docs.first;
        final inventoryItem = InventoryItem.fromJson(inventoryDoc.data(), inventoryDoc.id);

        // Calculate new stock level
        final newStock = inventoryItem.currentStock - treatmentItem.quantity;

        // Update inventory item stock
        final inventoryRef = _firestore.collection('inventory').doc(inventoryItem.id);
        batch.update(inventoryRef, {
          'currentStock': newStock >= 0 ? newStock : 0, // Don't allow negative stock
          'lastUpdated': FieldValue.serverTimestamp(),
          'updatedBy': nurseId,
        });

        // Add stock transaction record
        final transactionRef = _firestore.collection('stock_transactions').doc();
        batch.set(transactionRef, {
          'itemId': inventoryItem.id,
          'itemName': inventoryItem.name,
          'quantityChange': -treatmentItem.quantity, // Negative for usage
          'type': 'usage',
          'reason': 'Used in patient treatment',
          'timestamp': FieldValue.serverTimestamp(),
          'userId': nurseId,
          'userName': nurseName,
          'relatedTreatmentId': treatmentId,
        });
      }
      // If no matching inventory item found, we still create the treatment
      // but don't update inventory
    } catch (e) {
      // Log error but don't fail the treatment creation
      FirebaseService.handleFirestoreError(e, OperationType.update, 'inventory');
    }
  }

  static Stream<List<Treatment>> getTreatments(String patientId) {
    return _firestore
        .collection('patients')
        .doc(patientId)
        .collection('treatments')
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return Treatment.fromJson(doc.data(), doc.id);
      }).toList();
    });
  }

  // Get all pending treatments across all patients for admin pricing
  static Future<List<Treatment>> getPendingTreatments() async {
    try {
      // One collection-group query across every patient's treatments,
      // instead of downloading all patients then querying each one
      // in turn (which got slower with every admission).
      try {
        final snapshot = await _firestore
            .collectionGroup('treatments')
            .where('pricingStatus', isEqualTo: 'pending')
            .get();
        final treatments = snapshot.docs
            .map((doc) => Treatment.fromJson(doc.data(), doc.id))
            .toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
        return treatments;
      } catch (_) {
        // Collection-group index/rules not ready: fall back to
        // per-patient queries, but run them in parallel batches.
        final patientsSnapshot = await _firestore.collection('patients').get();
        final pending = <Treatment>[];
        final docs = patientsSnapshot.docs;
        for (var i = 0; i < docs.length; i += 20) {
          final batch = docs.skip(i).take(20);
          final snapshots = await Future.wait(
            batch.map(
              (doc) => _firestore
                  .collection('patients')
                  .doc(doc.id)
                  .collection('treatments')
                  .where('pricingStatus', isEqualTo: 'pending')
                  .get(),
            ),
          );
          for (final snapshot in snapshots) {
            pending.addAll(
              snapshot.docs.map(
                (doc) => Treatment.fromJson(doc.data(), doc.id),
              ),
            );
          }
        }
        pending.sort((a, b) => b.timestamp.compareTo(a.timestamp));
        return pending;
      }
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.list, 'treatments');
      return [];
    }
  }


  // Update treatment with pricing information
  static Future<void> updateTreatmentPricing(Treatment treatment) async {
    try {
      // The treatment already knows its patient, so go straight to
      // the document instead of scanning every patient to find it.
      final treatmentRef = _firestore
          .collection('patients')
          .doc(treatment.patientId)
          .collection('treatments')
          .doc(treatment.id);
      final data = treatment.toJson();
      data['pricedAt'] = FieldValue.serverTimestamp();
      await treatmentRef.update(data);
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.update, 'treatments');
    }
  }

  // Payment operations
  static Future<void> addPayment(String patientId, Payment payment) async {
    try {
      // Start a batch write for atomic operations
      WriteBatch batch = _firestore.batch();

      // Add payment record
      final paymentRef = _firestore
          .collection('patients')
          .doc(patientId)
          .collection('payments')
          .doc();
      batch.set(paymentRef, payment.toJson());

      // Update patient's outstanding balance if it's a partial payment
      if (payment.paymentType == PaymentType.partial && payment.originalBillAmount != null) {
        final remainingBalance = payment.originalBillAmount! - payment.amount;
        final patientRef = _firestore.collection('patients').doc(patientId);
        batch.update(patientRef, {'outstandingBalance': remainingBalance});
      } else if (payment.paymentType == PaymentType.full) {
        // Clear outstanding balance for full payments
        final patientRef = _firestore.collection('patients').doc(patientId);
        batch.update(patientRef, {'outstandingBalance': 0});
      }

      await batch.commit();

      // 🔔 Send notification after successful payment recording
      try {
        // Get patient details for notification
        final patientDoc = await _firestore.collection('patients').doc(patientId).get();
        if (patientDoc.exists) {
          final patientData = patientDoc.data() as Map<String, dynamic>;
          final patientName = patientData['name'] as String;

          await NotificationService().notifyPaymentReceived(
            patientName: patientName,
            cashierName: payment.cashierName,
            patientId: patientId,
            paymentId: paymentRef.id,
            amount: payment.amount,
            paymentMethod: payment.paymentMethod,
          );
        }
      } catch (notificationError) {
        // Don't fail the main operation if notification fails
        print('Failed to send payment notification: $notificationError');
      }
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.create,
        'patients/$patientId/payments',
      );
    }
  }

  static Stream<List<Payment>> getPayments(String patientId) {
    return _firestore
        .collection('patients')
        .doc(patientId)
        .collection('payments')
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return Payment.fromJson(doc.data(), doc.id);
      }).toList();
    });
  }

  // Debt Forgiveness operations
  static Future<void> addDebtForgiveness(String patientId, DebtForgiveness forgiveness) async {
    try {
      // Start a batch write for atomic operations
      WriteBatch batch = _firestore.batch();

      // Add debt forgiveness record
      final forgivenessRef = _firestore
          .collection('patients')
          .doc(patientId)
          .collection('debt_forgiveness')
          .doc();
      batch.set(forgivenessRef, forgiveness.toJson());

      // Get current patient data to calculate new balance
      final patientDoc = await _firestore.collection('patients').doc(patientId).get();
      if (patientDoc.exists) {
        final currentBalance = patientDoc.data()?['outstandingBalance'] as int? ?? 0;
        final newBalance = currentBalance - forgiveness.forgivenAmount;

        // Update the patient's outstanding balance (subtract forgiven amount)
        final patientRef = _firestore.collection('patients').doc(patientId);
        batch.update(patientRef, {'outstandingBalance': newBalance >= 0 ? newBalance : 0});
      }

      await batch.commit();
    } catch (e) {
      FirebaseService.handleFirestoreError(
        e,
        OperationType.create,
        'patients/$patientId/debt_forgiveness',
      );
    }
  }

  static Stream<List<DebtForgiveness>> getDebtForgiveness(String patientId) {
    return _firestore
        .collection('patients')
        .doc(patientId)
        .collection('debt_forgiveness')
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return DebtForgiveness.fromJson(doc.data(), doc.id);
      }).toList();
    });
  }

  // Analytics
  static Future<Map<String, int>> getPatientStats() async {
    try {
      final today = DateTime.now();
      final startOfDay = DateTime(today.year, today.month, today.day);
      final endOfDay = startOfDay.add(const Duration(days: 1));
      final patients = _firestore.collection('patients');

      // Count aggregations only: no patient documents are downloaded,
      // and pending/today treatments are counted across all patients
      // in two collection-group queries instead of two queries per
      // active patient, one after another.
      final counts = await Future.wait([
        patients.count().get(),
        patients
            .where('status', isEqualTo: PatientStatus.active.name)
            .count()
            .get(),
        patients
            .where('status', isEqualTo: PatientStatus.discharged.name)
            .count()
            .get(),
        patients
            .where('createdAt',
                isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
            .where('createdAt', isLessThan: Timestamp.fromDate(endOfDay))
            .count()
            .get(),
      ]);

      var pendingTreatments = 0;
      var todayTreatments = 0;
      try {
        final treatmentCounts = await Future.wait([
          _firestore
              .collectionGroup('treatments')
              .where('pricingStatus', isEqualTo: 'pending')
              .count()
              .get(),
          _firestore
              .collectionGroup('treatments')
              .where('timestamp',
                  isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
              .where('timestamp', isLessThan: Timestamp.fromDate(endOfDay))
              .count()
              .get(),
        ]);
        pendingTreatments = treatmentCounts[0].count ?? 0;
        todayTreatments = treatmentCounts[1].count ?? 0;
      } catch (_) {
        // Collection-group index not ready yet; patient counts above
        // are still correct, treatment counts report 0 rather than
        // blocking the dashboard on a per-patient scan.
      }

      return {
        'total': counts[0].count ?? 0,
        'active': counts[1].count ?? 0,
        'discharged': counts[2].count ?? 0,
        'pendingTreatments': pendingTreatments,
        'todayAdmissions': counts[3].count ?? 0,
        'todayTreatments': todayTreatments,
      };
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.list, 'patients');
      return {
        'total': 0,
        'active': 0,
        'discharged': 0,
        'pendingTreatments': 0,
        'todayAdmissions': 0,
        'todayTreatments': 0,
      };
    }
  }

  // Inventory operations
  static Stream<List<InventoryItem>> getInventoryItems({InventoryCategory? category, StockStatus? stockStatus}) {
    Query query = _firestore.collection('inventory');

    if (category != null) {
      query = query.where('category', isEqualTo: category.displayName);
    }

    return query.snapshots().map((snapshot) {
      final items = snapshot.docs.map((doc) {
        return InventoryItem.fromJson(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();

      // Filter by stock status if specified
      if (stockStatus != null) {
        return items.where((item) => item.stockStatus == stockStatus).toList();
      }

      // Sort by name
      items.sort((a, b) => a.name.compareTo(b.name));
      return items;
    });
  }

  static Future<void> createInventoryItem(InventoryItem item, String userId) async {
    try {
      final data = item.toJson();
      data['lastUpdated'] = FieldValue.serverTimestamp();
      data['updatedBy'] = userId;

      await _firestore.collection('inventory').add(data);
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.create, 'inventory');
    }
  }

  static Future<void> updateInventoryItem(InventoryItem item, String userId) async {
    try {
      final data = item.toJson();
      data['lastUpdated'] = FieldValue.serverTimestamp();
      data['updatedBy'] = userId;

      await _firestore.collection('inventory').doc(item.id).update(data);
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.update, 'inventory');
    }
  }

  static Future<void> updateStock(
    String itemId,
    int newStock,
    String userId,
    String userName,
    String reason,
    String transactionType,
    {String? relatedTreatmentId}
  ) async {
    try {
      // Start a batch write for atomic operations
      WriteBatch batch = _firestore.batch();

      // Get current item to calculate stock change
      final itemDoc = await _firestore.collection('inventory').doc(itemId).get();
      if (!itemDoc.exists) {
        throw Exception('Inventory item not found');
      }

      final currentItem = InventoryItem.fromJson(itemDoc.data()!, itemId);
      final stockChange = newStock - currentItem.currentStock;

      // Update inventory item
      final inventoryRef = _firestore.collection('inventory').doc(itemId);
      batch.update(inventoryRef, {
        'currentStock': newStock,
        'lastUpdated': FieldValue.serverTimestamp(),
        'updatedBy': userId,
      });

      // Add stock transaction record
      final transactionRef = _firestore.collection('stock_transactions').doc();
      batch.set(transactionRef, {
        'itemId': itemId,
        'itemName': currentItem.name,
        'quantityChange': stockChange,
        'type': transactionType,
        'reason': reason,
        'timestamp': FieldValue.serverTimestamp(),
        'userId': userId,
        'userName': userName,
        'relatedTreatmentId': relatedTreatmentId,
      });

      await batch.commit();
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.update, 'inventory');
    }
  }

  static Stream<List<StockTransaction>> getStockTransactions({String? itemId}) {
    Query query = _firestore.collection('stock_transactions');

    if (itemId != null) {
      query = query.where('itemId', isEqualTo: itemId);
    }

    return query
        .orderBy('timestamp', descending: true)
        .limit(100) // Limit to last 100 transactions
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return StockTransaction.fromJson(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  // Get low stock items for alerts
  static Future<List<InventoryItem>> getLowStockItems() async {
    try {
      final snapshot = await _firestore.collection('inventory').get();
      final items = snapshot.docs.map((doc) {
        return InventoryItem.fromJson(doc.data(), doc.id);
      }).toList();

      // Filter for low stock or out of stock items
      return items.where((item) =>
        item.stockStatus == StockStatus.lowStock ||
        item.stockStatus == StockStatus.outOfStock
      ).toList();
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.list, 'inventory');
      return [];
    }
  }

  // Get expiring items
  static Future<List<InventoryItem>> getExpiringItems() async {
    try {
      final snapshot = await _firestore.collection('inventory').get();
      final items = snapshot.docs.map((doc) {
        return InventoryItem.fromJson(doc.data(), doc.id);
      }).toList();

      // Filter for expiring or expired items
      return items.where((item) => item.isExpiringSoon || item.isExpired).toList();
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.list, 'inventory');
      return [];
    }
  }

  // Initialize inventory with default items
  static Future<void> initializeInventory(String userId) async {
    try {
      final inventorySnapshot = await _firestore.collection('inventory').get();
      if (inventorySnapshot.docs.isNotEmpty) {
        // Inventory already initialized
        return;
      }

      final batch = _firestore.batch();

      for (final itemData in DefaultInventoryItems.items) {
        final docRef = _firestore.collection('inventory').doc();
        final data = Map<String, dynamic>.from(itemData);
        data['lastUpdated'] = FieldValue.serverTimestamp();
        data['updatedBy'] = userId;

        batch.set(docRef, data);
      }

      await batch.commit();
    } catch (e) {
      FirebaseService.handleFirestoreError(e, OperationType.create, 'inventory');
    }
  }
}