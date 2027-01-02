import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/models/membership.dart';
import 'package:pronto_chat/models/user.dart';
import 'package:pronto_chat/models/department.dart';
import 'package:pronto_chat/models/project_group.dart';
import 'package:pronto_chat/models/project_report.dart';
import 'package:pronto_chat/models/chat_message.dart';
import 'package:pronto_chat/models/chat_polish_models.dart';
import 'package:pronto_chat/models/poll_model.dart';
import 'package:pronto_chat/models/mention_inbox_item.dart';
import 'package:pronto_chat/models/media_ref.dart';
import 'package:pronto_chat/services/admin_metrics_invalidator.dart';
import 'package:pronto_chat/utils/search_token_util.dart';

class DBService {
  // ══════════════════════════════════════════════════════════════════════════
  // SINGLETON
  // ══════════════════════════════════════════════════════════════════════════

  static final DBService instance = DBService._internal();
  late final FirebaseFirestore _db;

  DBService._internal() {
    _db = FirebaseFirestore.instance;
  }

  // ── Collection / subcollection name constants ─────────────────────────────
  final String _userCollection = 'Users';
  final String _conversationCollection = 'Conversations';
  final String _messagesSubcollection = 'Messages';
  final String _userConvSubcollection =
      'conversations'; // lives under Users/{uid}
  final String _firmsCollection = 'Firms';
  final String _membershipsCollection = 'Memberships';

  // ══════════════════════════════════════════════════════════════════════════
  // USERS
  // ══════════════════════════════════════════════════════════════════════════

  /// Create a new user document in Firestore.
  /// Called immediately after Firebase Auth account creation.
  Future<void> createUserInDB(
    String uid,
    String name,
    String email,
    String imageURL, {
    MediaRef? avatar,
  }) async {
    try {
      await _db.collection(_userCollection).doc(uid).set({
        'name': name,
        'nameLower': name.toLowerCase(),
        'email': email,
        'image': imageURL,
        if (avatar != null) 'avatar': avatar.toMap(),
        'lastSeen':
            FieldValue.serverTimestamp(), // ← use server time, not device
        'createdAt': FieldValue.serverTimestamp(),
      });
      print('✅ User created in Firestore: $uid');
    } catch (e) {
      print('❌ Error creating user: $e');
      rethrow;
    }
  }

  /// Fetch a single user's data by UID.
  /// Returns null if the document doesn't exist.
  Future<Map<String, dynamic>?> getUserData(String uid) async {
    try {
      final doc = await _db.collection(_userCollection).doc(uid).get();
      if (doc.exists) return {'uid': doc.id, ...doc.data()!};
      return null;
    } catch (e) {
      print('❌ Error getting user data: $e');
      return null;
    }
  }

  /// Partially update a user document.
  /// Pass only the fields you want to change, e.g. {'image': newUrl}.
  Future<void> updateUserData(String uid, Map<String, dynamic> data) async {
    try {
      await _db.collection(_userCollection).doc(uid).update(data);
      print('✅ User data updated: $uid');
    } catch (e) {
      print('❌ Error updating user data: $e');
      rethrow;
    }
  }

  /// Stamp the user's lastSeen field — call this on app resume / login.
  Future<void> updateLastSeen(String uid) async {
    try {
      await _db.collection(_userCollection).doc(uid).set({
        'lastSeen': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('❌ Error updating lastSeen: $e');
      // Not critical — swallow the error so it doesn't surface to the user
    }
  }

  /// Permanently delete a user document.
  /// Does NOT delete their Auth account or Storage files — handle those separately.
  Future<void> deleteUser(String uid) async {
    try {
      await _db.collection(_userCollection).doc(uid).delete();
      print('✅ User deleted: $uid');
    } catch (e) {
      print('❌ Error deleting user: $e');
      rethrow;
    }
  }

  /// Search users by name prefix — powers the "new conversation" search bar.
  /// Firestore has no native full-text search; this is a prefix match.
  /// Replace with Algolia/Typesense for production-grade search.
  Future<List<Map<String, dynamic>>> searchUsers(String query) async {
    try {
      final q = query.toLowerCase().trim();

      // Guard — don't fire a query for empty input
      if (q.isEmpty) return [];

      final result = await _db
          .collection(_userCollection)
          .where('nameLower', isGreaterThanOrEqualTo: q)
          .where('nameLower', isLessThanOrEqualTo: '$q\uf8ff')
          .limit(10)
          .get();

      return result.docs.map((doc) => {'uid': doc.id, ...doc.data()}).toList();
    } catch (e) {
      debugPrint('❌ searchUsers error: $e');
      return [];
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CONVERSATIONS
  // ══════════════════════════════════════════════════════════════════════════

  /// Create a conversation between two users.
  ///
  /// The conversationId is derived deterministically by sorting both UIDs and
  /// joining them with an underscore — this guarantees that User A starting a
  /// chat with User B and User B starting a chat with User A always produce the
  /// same document, preventing duplicate conversations.
  ///
  /// A WriteBatch is used so all three writes (master doc + both user previews)
  /// either all succeed or all fail — no partial state on network errors.
  /// FIX 1: Named parameters + String return type to match search_page.dart.
  /// FIX 2: Sorted UID pair for deterministic conversation ID — A→B and B→A
  ///         always resolve to the same document.
  /// FIX 3: Each user's subcollection entry now stores the OTHER person's
  ///         name/image, so the conversation list shows the correct profile.
  ///         Previously both entries used currentUserName/Image, meaning the
  ///         current user always saw their own name/avatar in the list.
  /// FIX 4: Existence check via the user's OWN subcollection (isOwner rule)
  ///         instead of the Conversations doc (isConversationMember rule),
  ///         which was always denied for new conversations.
  Future<String> createConversation({
    required String currentUid,
    required String otherUid,
    required String currentUserName,
    required String currentUserImage,
    required String otherUserName,
    required String otherUserImage,
  }) async {
    try {
      // Deterministic ID — sort so A↔B always maps to the same document
      final List<String> ids = [currentUid, otherUid]..sort();
      final String conversationId = ids.join('_');

      // FIX 4: Check existence via the user's own subcollection —
      // the isOwner rule always allows this read, unlike isConversationMember
      // which denies reads on documents that don't exist yet.
      final existingDoc = await _db
          .collection(_userCollection)
          .doc(currentUid)
          .collection(_userConvSubcollection)
          .doc(conversationId)
          .get();

      if (existingDoc.exists) {
        debugPrint('ℹ️  Conversation already exists: $conversationId');
        return conversationId;
      }

      final WriteBatch batch = _db.batch();

      // Master conversation document
      batch.set(_db.collection(_conversationCollection).doc(conversationId), {
        'members': [currentUid, otherUid],
        'lastMessage': '',
        'timestamp': FieldValue.serverTimestamp(),
        'createdAt': FieldValue.serverTimestamp(),
      });

      // FIX 3: Current user's entry shows the OTHER user's name/image
      batch.set(
        _db
            .collection(_userCollection)
            .doc(currentUid)
            .collection(_userConvSubcollection)
            .doc(conversationId),
        {
          'chatId': conversationId,
          'name': otherUserName, // ← other person's name
          'image': otherUserImage, // ← other person's image
          'lastMessage': '',
          'timestamp': FieldValue.serverTimestamp(),
          'unseenCount': 0,
        },
      );

      // FIX: Other user's entry shows the CURRENT user's name/image.
      // This was accidentally omitted — without it the receiver has no
      // subcollection doc, so sendMessage's batch.update() on that path
      // always fails with permission-denied (update on non-existent doc).
      batch.set(
        _db
            .collection(_userCollection)
            .doc(otherUid)
            .collection(_userConvSubcollection)
            .doc(conversationId),
        {
          'chatId': conversationId,
          'name': currentUserName, // ← current user's name
          'image': currentUserImage, // ← current user's image
          'lastMessage': '',
          'timestamp': FieldValue.serverTimestamp(),
          'unseenCount': 0,
        },
      );

      await batch.commit();
      debugPrint('✅ Conversation created: $conversationId');
      return conversationId;
    } catch (e) {
      debugPrint('❌ Error creating conversation: $e');
      rethrow;
    }
  }

  Future<void> markConversationAsSeen({
    required String conversationId,
    required String uid,
  }) async {
    try {
      // This is a more scalable approach. Instead of reading and writing every
      // message document, we just update the user's conversation preview.
      // The `unseenCount` is reset, and a `lastReadTimestamp` can be added
      // for more granular "seen" logic in the UI if needed.
      await _db
          .collection(_userCollection)
          .doc(uid)
          .collection(_userConvSubcollection)
          .doc(conversationId)
          .update({
            'unseenCount': 0,
            'lastReadTimestamp': FieldValue.serverTimestamp(),
          });
      // The previous implementation that updated `seenBy` on every message
      // was removed as it does not scale well with long conversations.
    } catch (e) {
      print('❌ Error marking conversation as seen: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // MESSAGES
  // ══════════════════════════════════════════════════════════════════════════

  /// Send a message of any supported type.
  ///
  /// Supported types:
  ///   'text'     → content is the message string
  ///   'image'    → content is a Firebase Storage download URL
  ///   'video'    → content is a Firebase Storage download URL
  ///   'audio'    → content is a Firebase Storage download URL (voice note)
  ///   'location' → content is "latitude,longitude" e.g. "5.6037,0.1870"
  ///
  /// Optional fields (image / video / audio only):
  ///   thumbnail  → preview image URL
  ///   duration   → length in seconds
  ///   size       → file size in bytes
  ///
  /// Uses a WriteBatch so the message write and all preview updates are atomic.
  Future<void> sendMessage({
    required String conversationId,
    required String senderId,
    required String receiverId,
    required String type,
    required String content,
    String? senderName,
    List<MessageMention>? mentions,
    MessageReplyTo? replyTo,
    String? thumbnail,
    int? duration,
    int? size,
    MediaRef? media,
    String? noticeId,
  }) async {
    try {
      // ── Build message payload ─────────────────────────────────────────────
      final Map<String, dynamic> messageData = {
        'senderId': senderId,
        'senderName': senderName ?? '',
        'type': type,
        'content': content,
        'text': content,
        'timestamp': FieldValue.serverTimestamp(),
        'seenBy': [senderId], // sender has implicitly seen their own message
        'deleted': false,
      };

      if (media != null) {
        messageData['media'] = media.toMap();
      }

      if (noticeId != null && noticeId.trim().isNotEmpty) {
        messageData['noticeId'] = noticeId.trim();
      }

      if (mentions != null && mentions.isNotEmpty) {
        messageData['mentions'] = mentions.map((m) => m.toMap()).toList();
        if (mentions.any((m) => m.uid == 'all')) {
          messageData['hasAllMention'] = true;
        }
      }

      if (replyTo != null) {
        messageData['replyTo'] = replyTo.toMap();
      }

      // Only write optional fields when they carry a value — keeps docs lean
      if (thumbnail != null) messageData['thumbnail'] = thumbnail;
      if (duration != null) messageData['duration'] = duration;
      if (size != null) messageData['size'] = size;

      // ── Human-readable preview for the conversation list ──────────────────
      final String preview = (noticeId != null && noticeId.trim().isNotEmpty && content.trim().isEmpty)
          ? '📌 Shared a notice'
          : switch (type) {
              'text' => content,
              'image' => content.isNotEmpty ? '📷 $content' : '📷  Photo',
              'video' => '🎥  Video',
              'audio' => '🎤  Voice note',
              'location' => '📍  Location',
              _ => 'New message',
            };

      // ── Atomic batch: writes message, master preview, user previews, mentions ──
      final WriteBatch batch = _db.batch();

      // 1. New message document (auto-ID)
      final messageRef = _db
          .collection(_conversationCollection)
          .doc(conversationId)
          .collection(_messagesSubcollection)
          .doc();

      batch.set(messageRef, messageData);

      // 2. Update master conversation preview
      batch
          .update(_db.collection(_conversationCollection).doc(conversationId), {
            'lastMessage': preview,
            'lastMessageSender': senderId,
            'lastMessageSenderId': senderId,
            'lastMessageId': messageRef.id,
            'lastMessageAt': FieldValue.serverTimestamp(),
            'timestamp': FieldValue.serverTimestamp(),
          });

      // 3. Update sender's conversation preview
      batch.set(
        _db
            .collection(_userCollection)
            .doc(senderId)
            .collection(_userConvSubcollection)
            .doc(conversationId),
        {
          'lastMessage': preview,
          'timestamp': FieldValue.serverTimestamp(),
          'lastMessageAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      // 4. Update receiver's preview + atomically increment their unseenCount
      batch.set(
        _db
            .collection(_userCollection)
            .doc(receiverId)
            .collection(_userConvSubcollection)
            .doc(conversationId),
        {
          'lastMessage': preview,
          'timestamp': FieldValue.serverTimestamp(),
          'lastMessageAt': FieldValue.serverTimestamp(),
          'unseenCount': FieldValue.increment(1),
        },
        SetOptions(merge: true),
      );

      // 5. If receiver was mentioned, set hasMention = true on receiver's reads doc
      if (mentions != null && mentions.any((m) => m.uid == receiverId || m.uid == 'all')) {
        final receiverReadRef = _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection('reads')
            .doc(receiverId);

        batch.set(
          receiverReadRef,
          {'hasMention': true},
          SetOptions(merge: true),
        );
      }

      await batch.commit();
    } catch (e) {
      print('❌ Error sending message: $e');
      rethrow;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // REAL-TIME STREAMS
  // ══════════════════════════════════════════════════════════════════════════

  /// Stream the current user's conversation list, newest first.
  /// Powers the conversations list screen.
  /// Each document emitted is a Users/{uid}/conversations/{chatId} preview.
  // In db_service.dart
  Stream<QuerySnapshot> streamConversations(String userId) {
    return _db
        .collection(_userCollection)
        .doc(userId)
        .collection(_userConvSubcollection)
        .orderBy('timestamp', descending: true)
        .snapshots();
  }

  /// Stream all messages in a conversation, oldest first.
  /// Powers the chat screen.
  /// includeMetadataChanges: false means we only emit confirmed server writes,
  /// so the timestamp field is never null when the UI reads it.
  Stream<QuerySnapshot> streamMessages(String conversationId) {
    return _db
        .collection(_conversationCollection)
        .doc(conversationId)
        .collection(_messagesSubcollection)
        .orderBy('timestamp', descending: false)
        .snapshots(includeMetadataChanges: false);
  }

  // ══════════════════════════════════════════════════════════════════════════
  // DELETE
  // ══════════════════════════════════════════════════════════════════════════

  /// Removes the conversation from THIS user's list only.
  /// The other participant's chat and all messages are unaffected —
  /// this mirrors how WhatsApp handles "delete for me".
  Future<void> deleteConversationForUser({
    required String conversationId,
    required String uid,
  }) async {
    try {
      await _db
          .collection(_userCollection)
          .doc(uid)
          .collection(_userConvSubcollection)
          .doc(conversationId)
          .delete();
      print('✅ Conversation removed for user: $uid');
    } catch (e) {
      print('❌ Error deleting conversation: $e');
      rethrow;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // FIRMS (Multi-Tenant Support)
  // ══════════════════════════════════════════════════════════════════════════

  /// Create a firm with its admin user and membership in a single atomic operation.
  ///
  /// This method ensures that all three documents (Firm, User, Membership) are
  /// written together in a single batch. If any write fails, the entire operation
  /// is rolled back, preventing inconsistent state.
  ///
  /// Parameters:
  ///   - firmData: Firestore-compatible map (from Firm.toFirestore())
  ///   - userData: Firestore-compatible map (from AppUser.toFirestore())
  ///   - membershipData: Firestore-compatible map (from Membership.toFirestore())
  ///   - firmId: Document ID for the firm (can be auto-generated or custom)
  ///   - uid: Admin's Firebase Auth UID
  ///   - membershipId: Document ID for the membership (can be auto-generated)
  Future<Map<String, dynamic>> createFirmWithAdmin({
    required String firmId,
    required String uid,
    required String membershipId,
    required Map<String, dynamic> firmData,
    required Map<String, dynamic> userData,
    required Map<String, dynamic> membershipData,
  }) async {
    try {
      final WriteBatch batch = _db.batch();

      // 1. Create Firm document
      batch.set(_db.collection(_firmsCollection).doc(firmId), firmData);

      // 2. Create/Update User document with admin role
      batch.set(
        _db.collection(_userCollection).doc(uid),
        userData,
        SetOptions(merge: true), // Merge in case user already exists
      );

      // 3. Create Membership document linking user to firm
      batch.set(
        _db.collection(_membershipsCollection).doc(membershipId),
        membershipData,
      );

      // 4. Add admin to Firms/{firmId}/members/{uid} for directory listing
      final adminMemberRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .doc(uid);
      batch.set(adminMemberRef, {
        'name': userData['name'] ?? 'Admin',
        'role': 'admin',
        'status': 'active',
        'createdAt': FieldValue.serverTimestamp(),
        'avatarUrl': 'https://api.dicebear.com/7.x/avataaars/png?seed=${Uri.encodeComponent((userData['name'] as String?) ?? 'Admin')}',
      });

      await batch.commit();
      print('✅ Firm created with admin: firmId=$firmId, uid=$uid');

      return {'firmId': firmId, 'uid': uid, 'membershipId': membershipId};
    } catch (e) {
      print('❌ Error creating firm with admin: $e');
      rethrow;
    }
  }

  /// Fetch a single firm by ID.
  /// Returns a Firm object.
  Future<Firm> getFirm(String firmId) async {
    try {
      final doc = await _db.collection(_firmsCollection).doc(firmId).get();
      if (doc.exists) {
        return FirmFirestore.fromFirestore(doc);
      }
      throw Exception('Firm not found: $firmId');
    } catch (e) {
      print('❌ Error getting firm: $e');
      rethrow;
    }
  }

  /// Stream a firm document in real time.
  /// Emits an updated Firm whenever brand logo, colors, or details change.
  Stream<Firm?> streamFirm(String firmId) {
    return _db.collection(_firmsCollection).doc(firmId).snapshots().map((doc) {
      if (!doc.exists) return null;
      return FirmFirestore.fromFirestore(doc);
    });
  }

  /// Stream all firms for a given user (by uid).
  /// Returns a stream of Firm objects that the user is a member of.
  Stream<List<Firm>> getUserFirms(String uid) {
    return _db
        .collection(_membershipsCollection)
        .where('uid', isEqualTo: uid)
        .snapshots()
        .asyncMap((membershipSnapshot) async {
          if (membershipSnapshot.docs.isEmpty) {
            return [];
          }

          // Get unique firm IDs from memberships to avoid duplicate fetches.
          final firmIds = membershipSnapshot.docs
              .map((doc) => doc['firmId'] as String)
              .toSet()
              .toList();

          if (firmIds.isEmpty) {
            return [];
          }

          // Fetch firms in chunks to respect Firestore's 'whereIn' 30-item limit.
          // This avoids the N+1 query problem of fetching each firm individually.
          const int chunkSize = 30;
          final List<Firm> firms = [];

          for (var i = 0; i < firmIds.length; i += chunkSize) {
            final chunk = firmIds.sublist(
              i,
              i + chunkSize > firmIds.length ? firmIds.length : i + chunkSize,
            );

            if (chunk.isEmpty) continue;

            try {
              final firmDocs = await _db
                  .collection(_firmsCollection)
                  .where(FieldPath.documentId, whereIn: chunk)
                  .get();
              for (final doc in firmDocs.docs) {
                try {
                  firms.add(FirmFirestore.fromFirestore(doc));
                } catch (e) {
                  debugPrint(
                    '❌ Error parsing firm document ${doc.id}, skipping: $e',
                  );
                }
              }
            } catch (e) {
              debugPrint('❌ Error fetching firms chunk: $e');
            }
          }
          return firms;
        });
  }

  /// Get a specific membership record (linking a user to a firm).
  Future<Map<String, dynamic>> getMembership(String membershipId) async {
    try {
      final doc = await _db
          .collection(_membershipsCollection)
          .doc(membershipId)
          .get();
      if (doc.exists) {
        return {'membershipId': doc.id, ...doc.data()!};
      }
      throw Exception('Membership not found: $membershipId');
    } catch (e) {
      print('❌ Error getting membership: $e');
      rethrow;
    }
  }

  /// Update a firm document (e.g., update brand colors).
  Future<void> updateFirm(String firmId, Map<String, dynamic> data) async {
    try {
      await _db.collection(_firmsCollection).doc(firmId).update(data);
      print('✅ Firm updated: $firmId');
    } catch (e) {
      print('❌ Error updating firm: $e');
      rethrow;
    }
  }

  /// Update a membership status (e.g., approve pending employee).
  Future<void> updateMembership(
    String membershipId,
    Map<String, dynamic> data,
  ) async {
    try {
      await _db
          .collection(_membershipsCollection)
          .doc(membershipId)
          .update(data);
      print('✅ Membership updated: $membershipId');
    } catch (e) {
      print('❌ Error updating membership: $e');
      rethrow;
    }
  }

  /// Stream memberships matching the firmId and a specific status (e.g., pending, approved).
  Stream<List<Membership>> getMembershipsByStatus(String firmId, String status) {
    if (FirebaseAuth.instance.currentUser == null) {
      return Stream.value([]);
    }
    final statusList = (status == 'approved') ? ['approved', 'active'] : [status];
    return _db
        .collection(_membershipsCollection)
        .where('firmId', isEqualTo: firmId)
        .where('status', whereIn: statusList)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => MembershipFirestore.fromFirestore(doc))
            .toList());
  }

  /// Fetch user details (name, image, etc.) from the Users collection.
  Future<AppUser?> getUserDetails(String uid) async {
    if (FirebaseAuth.instance.currentUser == null) {
      return null;
    }
    try {
      final doc = await _db.collection(_userCollection).doc(uid).get();
      if (doc.exists) {
        return AppUserFirestore.fromFirestore(doc);
      }
      return null;
    } catch (e) {
      if (FirebaseAuth.instance.currentUser == null) return null;
      debugPrint('❌ Error getting user details: $e');
      return null;
    }
  }

  /// Update membership status (e.g., approved, rejected, or revoked).
  /// Also synchronizes the status inside the Firms/{firmId}/members/{uid} subcollection.
  Future<void> updateMembershipStatus(String membershipId, String newStatus) async {
    try {
      // Fetch the membership first to extract the uid and firmId
      final doc = await _db.collection(_membershipsCollection).doc(membershipId).get();
      if (!doc.exists) {
        throw Exception('Membership not found: $membershipId');
      }
      final data = doc.data()!;
      final String uid = data['uid'] ?? '';
      final String firmId = data['firmId'] ?? '';
      final String? preApprovedDocId = data['preApprovedDocId'] as String?;

      final WriteBatch batch = _db.batch();

      // 1. Update primary membership document status
      batch.update(_db.collection(_membershipsCollection).doc(membershipId), {
        'status': newStatus,
        if (newStatus == 'approved') 'approvedAt': FieldValue.serverTimestamp(),
        if (newStatus == 'revoked') 'revokedAt': FieldValue.serverTimestamp(),
        if (newStatus == 'rejected') 'rejectedAt': FieldValue.serverTimestamp(),
      });

      // 2. Synchronize status to the Firms/{firmId}/members/{uid} subcollection
      if (firmId.isNotEmpty && uid.isNotEmpty) {
        final firmMemberRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('members')
            .doc(uid);

        // Subcollection uses 'active' for approved users
        final String subcollectionStatus = (newStatus == 'approved') ? 'active' : newStatus;
        batch.set(firmMemberRef, {
          'status': subcollectionStatus,
          if (newStatus == 'approved') ...{
            'approvedAt': FieldValue.serverTimestamp(),
            'joinedAt': data['joinedAt'] ?? FieldValue.serverTimestamp(),
            'revokedAt': FieldValue.delete(),
          },
          if (newStatus == 'revoked') 'revokedAt': FieldValue.serverTimestamp(),
          if (newStatus == 'rejected') 'rejectedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }

      // 3. If approved and preApprovedDocId exists, mark PreApprovedStaff as joined and clear staff code
      if (newStatus == 'approved' && preApprovedDocId != null && preApprovedDocId.isNotEmpty && firmId.isNotEmpty) {
        final preApprovedRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('PreApprovedStaff')
            .doc(preApprovedDocId);
        batch.update(preApprovedRef, {
          'status': 'joined',
          'joinedAt': FieldValue.serverTimestamp(),
          'code': FieldValue.delete(),
          'codeExpiresAt': FieldValue.delete(),
          'codeUpdatedAt': FieldValue.delete(),
        });
      }

      await batch.commit();
      AdminMetricsInvalidator.bump();
      debugPrint('✅ Membership status updated: membershipId=$membershipId, newStatus=$newStatus');
    } catch (e) {
      debugPrint('❌ Error updating membership status: $e');
      rethrow;
    }
  }

  /// Stream active colleagues belonging to the given firm (scoped to Firm/{firmId}/members).
  Stream<List<Map<String, dynamic>>> streamFirmMembers(String firmId) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('members')
        .where('status', isEqualTo: 'active')
        .limit(50)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => {'uid': doc.id, ...doc.data()})
            .toList());
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ORCHESTRATION: Firm Signup (Atomic Operations)
  // ══════════════════════════════════════════════════════════════════════════

  /// Orchestrate the complete firm signup flow:
  /// 1. Create Firm document
  /// 2. Create/Update User document with super_admin role
  /// 3. Create Membership document linking user to firm (with status: approved)
  ///
  /// This method expects the Firebase Auth account to already exist.
  /// Call this AFTER Firebase Auth.createUserWithEmailAndPassword() succeeds.
  ///
  /// Returns the generated firmId on success.
  Future<String> signUpWithFirm({
    required String uid,
    required String email,
    required String adminName,
    required String firmName,
    required String primaryColor,
    String themeId = 'calm',
  }) async {
    try {
      final cleanEmail = email.trim().toLowerCase();
      final cleanAdminName = adminName.trim();
      final cleanFirmName = firmName.trim();

      // Guard against silently overwriting an active membership for a live firm
      final existingMembership =
          await _db.collection(_membershipsCollection).doc(uid).get();
      if (existingMembership.exists) {
        final mData = existingMembership.data() ?? {};
        final prevFirmId = mData['firmId'] as String? ?? '';
        final prevStatus = (mData['status'] as String? ?? '').toLowerCase();
        if (prevFirmId.isNotEmpty &&
            (prevStatus == 'active' ||
                prevStatus == 'approved' ||
                prevStatus == 'pending')) {
          final prevFirm =
              await _db.collection(_firmsCollection).doc(prevFirmId).get();
          if (prevFirm.exists) {
            throw Exception(
              'This account already belongs to an active workspace. Sign out to register a new firm with a separate email.',
            );
          }
        }
      }

      final firmRef = _db.collection(_firmsCollection).doc();
      final firmId = firmRef.id;
      final membershipId = uid;
      final nowTs = FieldValue.serverTimestamp();

      final firmData = {
        'name': cleanFirmName,
        'primaryColor': primaryColor,
        'themeId': themeId,
        'ownerUid': uid,
        'adminId': uid,
        'plan': 'trial',
        'status': 'active',
        'seatLimit': 20,
        'seatCount': 1,
        'showLastSeen': true,
        'showReadReceipts': true,
        'notices': {
          'leadsMayTargetBeyondOwnDepartment': true,
        },
        'termsAcceptedAt': nowTs,
        'createdAt': nowTs,
      };

      final userData = {
        'name': cleanAdminName,
        'nameLower': cleanAdminName.toLowerCase(),
        'email': cleanEmail,
        'role': 'super_admin',
        'ownedFirmId': firmId,
        'firmIds': FieldValue.arrayUnion([firmId]),
        'createdAt': nowTs,
        'lastSeen': nowTs,
      };

      final membershipData = {
        'uid': uid,
        'firmId': firmId,
        'email': cleanEmail,
        'status': 'active',
        'role': 'admin',
        'createdAt': nowTs,
        'joinedAt': nowTs,
        'approvedAt': nowTs,
      };

      final WriteBatch batch = _db.batch();
      batch.set(firmRef, firmData);
      batch.set(_db.collection(_userCollection).doc(uid), userData, SetOptions(merge: true));
      batch.set(_db.collection(_membershipsCollection).doc(membershipId), membershipData);

      batch.set(firmRef.collection('members').doc(uid), {
        'uid': uid,
        'name': cleanAdminName,
        'email': cleanEmail,
        'role': 'admin',
        'status': 'active',
        'avatarUrl': '',
        'joinedAt': nowTs,
        'createdAt': nowTs,
      });

      batch.set(firmRef.collection('conversations').doc(firmId), {
        'type': 'general',
        'name': 'General Team Chat',
        'lastMessage': '',
        'createdAt': nowTs,
        'timestamp': nowTs,
      });

      batch.set(firmRef.collection('conversations').doc('all_staff'), {
        'type': 'allStaff',
        'name': 'All Staff',
        'lastMessage': '',
        'createdAt': nowTs,
        'timestamp': nowTs,
      });

      await batch.commit();
      debugPrint('✅ Firm created with trial plan, admin membership, and default channels: firmId=$firmId, uid=$uid');
      return firmId;
    } catch (e) {
      debugPrint('❌ Error signing up with firm: $e');
      rethrow;
    }
  }

  /// Generate a secure 6-character alphanumeric staff code.
  static String generateStaffCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final random = Random.secure();
    return List.generate(6, (index) => chars[random.nextInt(chars.length)]).join();
  }

  /// Add pre-approved staff member with auto-generated 5-minute rotating verification code and increment seatCount.
  Future<String> addPreApprovedStaff({
    required String firmId,
    required String email,
    required String name,
    String? code,
    String? departmentId,
    MembershipRole role = MembershipRole.employee,
  }) async {
    try {
      final firmDoc = await _db.collection(_firmsCollection).doc(firmId).get();
      if (!firmDoc.exists) throw Exception('Firm not found: $firmId');
      
      final data = firmDoc.data()!;
      final int seatCount = (data['seatCount'] as num?)?.toInt() ?? 1;
      final String plan = (data['plan'] as String?) ?? 'trial';
      final int rawSeatLimit = (data['seatLimit'] as num?)?.toInt() ?? 20;
      final bool upgradeTrialCap = plan == 'trial' && rawSeatLimit < 20;
      final int seatLimit = upgradeTrialCap ? 20 : rawSeatLimit;

      if (seatCount >= seatLimit) {
        throw Exception('Trial seat limit of $seatLimit seats reached. Cannot add more staff.');
      }

      final cleanEmail = email.trim().toLowerCase();
      final finalCode = (code != null && code.trim().isNotEmpty) ? code.trim() : generateStaffCode();
      final now = DateTime.now();
      final codeExpiresAt = now.add(const Duration(minutes: 5));

      final staffRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('PreApprovedStaff')
          .doc();

      final WriteBatch batch = _db.batch();
      batch.set(staffRef, {
        'email': cleanEmail,
        'name': name.trim(),
        'code': finalCode,
        'codeExpiresAt': Timestamp.fromDate(codeExpiresAt),
        'codeUpdatedAt': FieldValue.serverTimestamp(),
        'status': 'invited',
        'role': role.name,
        if (departmentId != null && departmentId.isNotEmpty) 'departmentId': departmentId,
        'invitedAt': FieldValue.serverTimestamp(),
      });

      batch.update(_db.collection(_firmsCollection).doc(firmId), {
        'seatCount': FieldValue.increment(1),
        if (upgradeTrialCap) 'seatLimit': 20,
      });

      await batch.commit();
      AdminMetricsInvalidator.bump();
      debugPrint('✅ Pre-approved staff added: $cleanEmail (code: $finalCode, role: ${role.name}, dept: $departmentId, expires: $codeExpiresAt)');
      return finalCode;
    } catch (e) {
      debugPrint('❌ Error adding pre-approved staff: $e');
      rethrow;
    }
  }

  /// Reset / regenerate staff code for a pending employee with a fresh 5-minute expiration.
  Future<String> resetStaffCode({
    required String firmId,
    required String staffDocId,
  }) async {
    try {
      final newCode = generateStaffCode();
      final now = DateTime.now();
      final codeExpiresAt = now.add(const Duration(minutes: 5));

      final staffRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('PreApprovedStaff')
          .doc(staffDocId);

      await staffRef.update({
        'code': newCode,
        'codeExpiresAt': Timestamp.fromDate(codeExpiresAt),
        'codeUpdatedAt': FieldValue.serverTimestamp(),
      });

      debugPrint('🔄 Reset staff code for $staffDocId in firm $firmId to $newCode (expires in 5m)');
      return newCode;
    } catch (e) {
      debugPrint('❌ Error resetting staff code: $e');
      rethrow;
    }
  }

  /// Remove pre-approved staff member and decrement seatCount.
  Future<void> removePreApprovedStaff({
    required String firmId,
    required String staffDocId,
  }) async {
    try {
      final staffRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('PreApprovedStaff')
          .doc(staffDocId);

      final WriteBatch batch = _db.batch();
      batch.delete(staffRef);
      batch.update(_db.collection(_firmsCollection).doc(firmId), {
        'seatCount': FieldValue.increment(-1),
      });

      await batch.commit();
      AdminMetricsInvalidator.bump();
      debugPrint('✅ Pre-approved staff removed: $staffDocId');
    } catch (e) {
      debugPrint('❌ Error removing pre-approved staff: $e');
      rethrow;
    }
  }

  /// Stream pre-approved staff list for the admin console.
  Stream<List<Map<String, dynamic>>> streamPreApprovedStaff(String firmId) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('PreApprovedStaff')
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => {'id': doc.id, ...doc.data()})
            .toList());
  }

  /// Verify one-time code and onboard an employee in a single atomic transaction.
  Future<void> verifyAndOnboardEmployee({
    required String firmId,
    required String uid,
    required String email,
    required String name,
    required String code,
  }) async {
    try {
      final cleanEmail = email.trim().toLowerCase();
      final cleanCode = code.trim();

      // Check PreApprovedStaff for matching email and one-time code
      final query = await _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('PreApprovedStaff')
          .where('email', isEqualTo: cleanEmail)
          .get();

      if (query.docs.isEmpty) {
        throw Exception(
          'Email not found on pre-authorized staff list. Please contact your company administrator.',
        );
      }

      QueryDocumentSnapshot<Map<String, dynamic>>? matchedDoc;
      for (final doc in query.docs) {
        final docCode = (doc.data()['code'] as String?)?.trim();
        final docStatus = doc.data()['status'] as String?;
        if (docCode == cleanCode && docStatus == 'invited') {
          matchedDoc = doc;
          break;
        }
      }

      if (matchedDoc == null) {
        throw Exception(
          'Invalid or already used verification code. Please check with your company administrator.',
        );
      }

      final matchedData = matchedDoc.data();
      final expiresAt = (matchedData['codeExpiresAt'] as Timestamp?)?.toDate();
      if (expiresAt != null && DateTime.now().isAfter(expiresAt)) {
        throw Exception(
          'This staff code has expired. Staff codes reset every 5 minutes. Please request the latest code from your administrator.',
        );
      }

      final assignedDeptId = matchedData['departmentId'] as String?;
      final assignedRole = (matchedData['role'] as String?)?.toLowerCase() ?? 'employee';

      final WriteBatch batch = _db.batch();

      // 1. Mark pre-approved record as joined and completely remove staff code
      batch.update(matchedDoc.reference, {
        'status': 'joined',
        'joinedAt': FieldValue.serverTimestamp(),
        'uid': uid,
        'code': FieldValue.delete(),
        'codeExpiresAt': FieldValue.delete(),
        'codeUpdatedAt': FieldValue.delete(),
      });

      // 2. Write active membership in firms/{firmId}/members/{uid}
      final firmMemberRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .doc(uid);

      batch.set(
        firmMemberRef,
        {
          'name': name.trim(),
          'role': assignedRole,
          'status': 'active',
          if (assignedDeptId != null && assignedDeptId.isNotEmpty) 'departmentId': assignedDeptId,
          'joinedAt': FieldValue.serverTimestamp(),
          'avatarUrl': 'https://api.dicebear.com/7.x/avataaars/png?seed=${Uri.encodeComponent(name.trim())}',
        },
        SetOptions(merge: true),
      );

      // 3. Update Users/{uid} identity document
      final userRef = _db.collection(_userCollection).doc(uid);
      batch.set(
        userRef,
        {
          'name': name.trim(),
          'nameLower': name.trim().toLowerCase(),
          'email': cleanEmail,
          'role': assignedRole,
          'firmIds': FieldValue.arrayUnion([firmId]),
          'lastSeen': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      // 4. Update legacy Memberships/{uid} for backward compatibility
      final legacyMembershipRef = _db.collection(_membershipsCollection).doc(uid);
      batch.set(
        legacyMembershipRef,
        {
          'uid': uid,
          'firmId': firmId,
          'email': cleanEmail,
          'name': name.trim(),
          'status': 'active',
          'role': assignedRole,
          if (assignedDeptId != null && assignedDeptId.isNotEmpty) 'departmentId': assignedDeptId,
          'joinedAt': FieldValue.serverTimestamp(),
          'approvedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      await batch.commit();
      debugPrint('✅ Employee $cleanEmail successfully onboarded with role $assignedRole in $firmId');
    } catch (e) {
      debugPrint('❌ Error onboarding employee: $e');
      rethrow;
    }
  }

  /// Backward-compatible profile registration
  Future<void> registerEmployeeProfile({
    required String uid,
    required String firmId,
    required String name,
    required String email,
    String? jobTitle,
    bool isApproved = false,
    String? preApprovedDocId,
  }) async {
    try {
      final WriteBatch batch = _db.batch();
      final userRef = _db.collection(_userCollection).doc(uid);
      batch.set(
        userRef,
        {
          'name': name,
          'nameLower': name.toLowerCase(),
          'email': email,
          'role': 'employee',
          'firmIds': FieldValue.arrayUnion([firmId]),
          'createdAt': FieldValue.serverTimestamp(),
          'lastSeen': FieldValue.serverTimestamp(),
          if (jobTitle != null && jobTitle.isNotEmpty) 'jobTitle': jobTitle,
        },
        SetOptions(merge: true),
      );

      final membershipRef = _db.collection(_membershipsCollection).doc(uid);
      batch.set(
        membershipRef,
        {
          'uid': uid,
          'firmId': firmId,
          'email': email,
          'name': name,
          'status': isApproved ? 'active' : 'pending',
          'role': 'employee',
          'createdAt': FieldValue.serverTimestamp(),
          if (jobTitle != null && jobTitle.isNotEmpty) 'jobTitle': jobTitle,
          if (isApproved) 'joinedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      final firmMemberRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .doc(uid);
      batch.set(
        firmMemberRef,
        {
          'name': name,
          'role': 'employee',
          'status': isApproved ? 'active' : 'pending',
          'joinedAt': FieldValue.serverTimestamp(),
          'createdAt': FieldValue.serverTimestamp(),
          'avatarUrl': 'https://api.dicebear.com/7.x/avataaars/png?seed=${Uri.encodeComponent(name)}',
        },
        SetOptions(merge: true),
      );

      await batch.commit();
      debugPrint('✅ Employee profile registered: uid=$uid, firmId=$firmId');
    } catch (e) {
      debugPrint('❌ Error in registerEmployeeProfile: $e');
      rethrow;
    }
  }
  // ══════════════════════════════════════════════════════════════════════════
  // DEPARTMENTS
  // ══════════════════════════════════════════════════════════════════════════

  /// Create a department and its dedicated conversation in a single atomic WriteBatch.
  Future<String> createDepartment({
    required String firmId,
    required String name,
    String? headUid,
  }) async {
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    if (currentUid == null) throw Exception('User not authenticated');

    final deptRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .doc();

    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc();

    final WriteBatch batch = _db.batch();

    // 1. Department Conversation (Type 'department', no participant array per Decision 2)
    batch.set(convRef, {
      'type': 'department',
      'departmentId': deptRef.id,
      'name': name.trim(),
      'createdAt': FieldValue.serverTimestamp(),
      'timestamp': FieldValue.serverTimestamp(),
      'lastMessage': '',
    });

    // 2. Department Document
    batch.set(deptRef, {
      'name': name.trim(),
      if (headUid != null && headUid.isNotEmpty) 'headUid': headUid,
      'conversationId': convRef.id,
      'status': 'active',
      'createdAt': FieldValue.serverTimestamp(),
      'createdBy': currentUid,
    });

    // 3. If a Department Head is designated at creation, promote to lead and assign department
    if (headUid != null && headUid.isNotEmpty) {
      final headMemberRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .doc(headUid);
      final headLegacyRef = _db.collection(_membershipsCollection).doc(headUid);

      batch.update(headMemberRef, {
        'role': MembershipRole.lead.name,
        'departmentId': deptRef.id,
      });
      batch.set(
        headLegacyRef,
        {
          'firmId': firmId,
          'uid': headUid,
          'role': MembershipRole.lead.name,
          'departmentId': deptRef.id,
        },
        SetOptions(merge: true),
      );
    }

    await batch.commit();
    AdminMetricsInvalidator.bump();
    debugPrint('✅ Department created: ${deptRef.id} with conversation ${convRef.id}');
    return deptRef.id;
  }

  /// Rename department and update its conversation name.
  Future<void> renameDepartment(
    String firmId,
    String deptId,
    String conversationId,
    String newName,
  ) async {
    final WriteBatch batch = _db.batch();
    final deptRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .doc(deptId);
    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);

    batch.update(deptRef, {'name': newName.trim()});
    batch.update(convRef, {'name': newName.trim()});

    await batch.commit();
    debugPrint('✅ Department $deptId renamed to $newName');
  }

  /// Update department head / lead:
  /// Updates department doc, assigns the head to this department, promotes their role to 'lead',
  /// and updates previous head if changed.
  Future<void> updateDepartmentHead(
    String firmId,
    String deptId,
    String? headUid,
  ) async {
    final deptRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .doc(deptId);

    final deptSnap = await deptRef.get();
    final oldHeadUid = deptSnap.data()?['headUid'] as String?;

    final batch = _db.batch();

    // 1. Update department document headUid
    batch.update(deptRef, {
      'headUid': (headUid != null && headUid.isNotEmpty)
          ? headUid
          : FieldValue.delete(),
    });

    // 2. If new head assigned, promote to lead and assign department
    if (headUid != null && headUid.isNotEmpty) {
      final newHeadMemberRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .doc(headUid);
      final newHeadLegacyRef =
          _db.collection(_membershipsCollection).doc(headUid);

      batch.update(newHeadMemberRef, {
        'role': MembershipRole.lead.name,
        'departmentId': deptId,
      });

      batch.set(
        newHeadLegacyRef,
        {
          'firmId': firmId,
          'uid': headUid,
          'role': MembershipRole.lead.name,
          'departmentId': deptId,
        },
        SetOptions(merge: true),
      );
    }

    // 3. If previous head is being replaced or cleared
    if (oldHeadUid != null &&
        oldHeadUid.isNotEmpty &&
        oldHeadUid != headUid) {
      // Check if old head is head of any other active department
      final otherDeptsSnap = await _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('departments')
          .where('headUid', isEqualTo: oldHeadUid)
          .where('status', isEqualTo: 'active')
          .get();

      // Filter out current dept
      final isStillHeadOfOther = otherDeptsSnap.docs
          .any((d) => d.id != deptId);

      if (!isStillHeadOfOther) {
        final oldHeadMemberRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('members')
            .doc(oldHeadUid);
        final oldHeadLegacyRef =
            _db.collection(_membershipsCollection).doc(oldHeadUid);

        // Revert to employee role
        batch.update(oldHeadMemberRef, {
          'role': MembershipRole.employee.name,
        });
        batch.set(
          oldHeadLegacyRef,
          {
            'firmId': firmId,
            'uid': oldHeadUid,
            'role': MembershipRole.employee.name,
          },
          SetOptions(merge: true),
        );
      }
    }

    await batch.commit();
    debugPrint('✅ Department $deptId head updated: $headUid (previous: $oldHeadUid)');
  }

  /// Archive department: requires that active members are reassigned first.
  Future<void> archiveDepartment(String firmId, String deptId) async {
    final activeMemberCount = await getDepartmentHeadcount(firmId, deptId);
    if (activeMemberCount > 0) {
      throw Exception(
        'Cannot archive department with $activeMemberCount assigned active member(s). Please reassign them first.',
      );
    }

    final deptRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .doc(deptId);

    await deptRef.update({'status': 'archived'});
    AdminMetricsInvalidator.bump();
    debugPrint('✅ Department $deptId archived');
  }

  /// Stream all departments for a firm.
  Stream<List<Department>> streamDepartments(String firmId) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .snapshots()
        .map((snapshot) {
      return snapshot.docs
          .map((doc) => Department.fromFirestore(doc, firmId))
          .toList();
    });
  }

  /// Get all departments for a firm.
  Future<List<Department>> getDepartments(String firmId) async {
    final snapshot = await _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .get();
    return snapshot.docs
        .map((doc) => Department.fromFirestore(doc, firmId))
        .toList();
  }

  /// Get a single department document.
  Future<Department?> getDepartment(String firmId, String deptId) async {
    final doc = await _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('departments')
        .doc(deptId)
        .get();
    if (!doc.exists) return null;
    return Department.fromFirestore(doc, firmId);
  }

  /// Get active headcount for a department using Firestore count() aggregate query.
  Future<int> getDepartmentHeadcount(String firmId, String deptId) async {
    try {
      final aggregateQuery = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .where('departmentId', isEqualTo: deptId)
          .where('status', isEqualTo: 'active')
          .count();

      final snapshot = await aggregateQuery.get();
      return snapshot.count ?? 0;
    } catch (e) {
      debugPrint('Error getting department headcount: $e');
      final docs = await _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('members')
          .where('departmentId', isEqualTo: deptId)
          .where('status', isEqualTo: 'active')
          .get();
      return docs.docs.length;
    }
  }

  /// Stream messages for a department conversation.
  Stream<List<ChatMessage>> streamDepartmentMessages(
    String firmId,
    String conversationId,
  ) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId)
        .collection('messages')
        .orderBy('timestamp', descending: true)
        .limit(100)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return ChatMessage.fromMap(doc.data(), doc.id);
      }).toList();
    });
  }

  /// Fan out mentions to individual reads documents and to the mentions inbox.
  /// Deduplicates recipients, caps fan-out to 5, and records @all without fan-out.
  void _fanOutMentionsToBatch({
    required WriteBatch batch,
    String? firmId,
    required String conversationId,
    required DocumentReference convRef,
    required String msgId,
    required String senderId,
    required String senderName,
    required String text,
    List<MessageMention>? mentions,
  }) {
    if (mentions == null || mentions.isEmpty) return;

    final Set<String> distinctTargetUids = {};
    bool hasAll = false;

    for (final m in mentions) {
      if (m.uid == 'all') {
        hasAll = true;
      } else if (m.uid.isNotEmpty && m.uid != senderId) {
        distinctTargetUids.add(m.uid);
      }
    }

    if (hasAll) {
      batch.set(
        convRef,
        {'lastAllMentionAt': FieldValue.serverTimestamp()},
        SetOptions(merge: true),
      );
    }

    // Cap fan-out per message to 5
    int count = 0;
    for (final targetUid in distinctTargetUids) {
      if (count >= 5) break;
      count++;

      // 1. Mark hasMention on receiver's reads doc
      final targetReadRef = convRef.collection('reads').doc(targetUid);
      batch.set(targetReadRef, {'hasMention': true}, SetOptions(merge: true));

      // 2. Mentions inbox: firms/{firmId}/mentions/{uid}/items/{messageId}
      if (firmId != null && firmId.isNotEmpty) {
        final mentionInboxRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('mentions')
            .doc(targetUid)
            .collection('items')
            .doc(msgId);

        batch.set(mentionInboxRef, {
          'conversationId': conversationId,
          'messageId': msgId,
          'senderId': senderId,
          'senderName': senderName,
          'snippet': text.length > 100 ? text.substring(0, 100) : text,
          'createdAt': FieldValue.serverTimestamp(),
          'read': false,
        });
      }
    }
  }

  /// Send a message to a department conversation.
  Future<void> sendDepartmentMessage({
    required String firmId,
    required String conversationId,
    required String senderId,
    required String senderName,
    required String text,
    List<MessageMention>? mentions,
    MessageReplyTo? replyTo,
    String type = 'text',
    MediaRef? media,
    String? noticeId,
  }) async {
    final msgId = 'msg_${DateTime.now().millisecondsSinceEpoch}';
    final cleanNoticeId = noticeId?.trim();
    final chatMsg = ChatMessage(
      messageId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      timestamp: DateTime.now(),
      type: type,
      mentions: mentions ?? const [],
      replyTo: replyTo,
      media: media,
      noticeId: (cleanNoticeId != null && cleanNoticeId.isNotEmpty)
          ? cleanNoticeId
          : null,
    );

    final WriteBatch batch = _db.batch();
    final msgRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId)
        .collection('messages')
        .doc(msgId);

    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);

    final preview = type == 'image'
        ? (text.isNotEmpty ? '📷 $text' : '📷  Photo')
        : ((cleanNoticeId != null && cleanNoticeId.isNotEmpty && text.trim().isEmpty)
            ? '📌 Shared a notice'
            : text);

    batch.set(msgRef, chatMsg.toMap());
    batch.update(convRef, {
      'lastMessage': preview,
      'lastMessageSender': senderId,
      'lastMessageSenderId': senderId,
      'lastMessageId': msgId,
      'lastMessageAt': FieldValue.serverTimestamp(),
      'timestamp': FieldValue.serverTimestamp(),
    });

    _fanOutMentionsToBatch(
      batch: batch,
      firmId: firmId,
      conversationId: conversationId,
      convRef: convRef,
      msgId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      mentions: mentions,
    );

    await batch.commit();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // GENERAL & ALL-STAFF CHANNELS
  // ══════════════════════════════════════════════════════════════════════════

  /// Ensures that the default general open chat conversation exists for the given firm.
  Future<String> ensureGeneralChannel(String firmId) async {
    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(firmId);

    final doc = await convRef.get();
    if (!doc.exists) {
      await convRef.set({
        'type': 'general',
        'name': 'General Team Chat',
        'createdAt': FieldValue.serverTimestamp(),
        'timestamp': FieldValue.serverTimestamp(),
        'lastMessage': '',
      }, SetOptions(merge: true));
      debugPrint('✅ General team chat initialized for firm: $firmId');
    }
    return firmId;
  }

  /// Ensures that the default allStaff conversation exists for the given firm.
  Future<String> ensureAllStaffChannel(String firmId) async {
    const convId = 'all_staff';
    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(convId);

    try {
      final doc = await convRef.get();
      if (!doc.exists) {
        await convRef.set({
          'type': 'allStaff',
          'name': 'All Staff',
          'createdAt': FieldValue.serverTimestamp(),
          'timestamp': FieldValue.serverTimestamp(),
          'lastMessage': '',
        });
        debugPrint('✅ Default allStaff channel initialized for firm: $firmId');
      }
    } catch (e) {
      debugPrint('Notice: ensureAllStaffChannel deferred: $e');
    }
    return convId;
  }

  /// Stream messages in the allStaff channel.
  Stream<List<ChatMessage>> streamAllStaffMessages(String firmId) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc('all_staff')
        .collection('messages')
        .orderBy('timestamp', descending: true)
        .limit(100)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return ChatMessage.fromMap(doc.data(), doc.id);
      }).toList();
    });
  }

  /// Post a message to the allStaff channel or general chat.
  Future<void> sendAllStaffMessage({
    required String firmId,
    String conversationId = 'all_staff',
    required String senderId,
    required String senderName,
    required String text,
    List<MessageMention>? mentions,
    MessageReplyTo? replyTo,
    String type = 'text',
    MediaRef? media,
    String? noticeId,
  }) async {
    final msgId = 'msg_${DateTime.now().millisecondsSinceEpoch}';
    final cleanNoticeId = noticeId?.trim();
    final chatMsg = ChatMessage(
      messageId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      timestamp: DateTime.now(),
      type: type,
      mentions: mentions ?? const [],
      replyTo: replyTo,
      media: media,
      noticeId: (cleanNoticeId != null && cleanNoticeId.isNotEmpty)
          ? cleanNoticeId
          : null,
    );

    final WriteBatch batch = _db.batch();
    final msgRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId)
        .collection('messages')
        .doc(msgId);

    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);

    final preview = type == 'image'
        ? (text.isNotEmpty ? '📷 $text' : '📷  Photo')
        : ((cleanNoticeId != null && cleanNoticeId.isNotEmpty && text.trim().isEmpty)
            ? '📌 Shared a notice'
            : text);

    batch.set(msgRef, chatMsg.toMap());
    batch.set(convRef, {
      'type': conversationId == 'all_staff' ? 'allStaff' : 'general',
      'lastMessage': preview,
      'lastMessageSender': senderId,
      'lastMessageSenderId': senderId,
      'lastMessageId': msgId,
      'lastMessageAt': FieldValue.serverTimestamp(),
      'timestamp': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    _fanOutMentionsToBatch(
      batch: batch,
      firmId: firmId,
      conversationId: conversationId,
      convRef: convRef,
      msgId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      mentions: mentions,
    );

    await batch.commit();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // PROJECT GROUPS
  // ══════════════════════════════════════════════════════════════════════════

  /// Create a project group conversation and its metadata doc.
  Future<String> createProjectGroup({
    required String firmId,
    required String name,
    required String ownerUid,
    required List<String> participantIds,
  }) async {
    final allParticipants = participantIds.toSet().toList();
    if (!allParticipants.contains(ownerUid)) {
      allParticipants.add(ownerUid);
    }

    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc();

    final projRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('projects')
        .doc(convRef.id);

    final WriteBatch batch = _db.batch();

    // 1. Project Conversation
    batch.set(convRef, {
      'type': 'project',
      'name': name.trim(),
      'ownerUid': ownerUid,
      'participantIds': allParticipants,
      'status': 'active',
      'createdAt': FieldValue.serverTimestamp(),
      'timestamp': FieldValue.serverTimestamp(),
      'lastMessage': '',
    });

    // 2. Project Metadata for Admin Dashboard (metadata only, no message text)
    batch.set(projRef, {
      'name': name.trim(),
      'ownerUid': ownerUid,
      'conversationId': convRef.id,
      'participantIds': allParticipants,
      'memberCount': allParticipants.length,
      'status': 'active',
      'createdAt': FieldValue.serverTimestamp(),
    });

    await batch.commit();
    debugPrint('✅ Project group created: ${convRef.id}');
    return convRef.id;
  }

  /// Stream project groups for admin dashboard (reads projects metadata only, never conversation/messages).
  Stream<List<ProjectGroup>> streamProjectGroupsForAdmin(String firmId) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('projects')
        .snapshots()
        .map((snapshot) {
      return snapshot.docs
          .map((doc) => ProjectGroup.fromFirestore(doc, firmId))
          .toList();
    });
  }

  /// Stream project conversations that the current user is a participant of.
  Stream<List<Map<String, dynamic>>> streamProjectConversationsForUser(
    String firmId,
    String uid,
  ) {
    late StreamController<List<Map<String, dynamic>>> controller;
    StreamSubscription? convSub;
    StreamSubscription? projSub;

    void startFallback() {
      if (controller.isClosed) return;
      projSub?.cancel();
      projSub = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('projects')
          .snapshots()
          .listen(
        (projSnap) {
          final list = projSnap.docs
              .where((doc) {
                final data = doc.data();
                final pIds = (data['participantIds'] as List<dynamic>?)
                        ?.map((e) => e.toString())
                        .toList() ??
                    [];
                final ownerUid = data['ownerUid'] as String? ?? '';
                final status = data['status'] as String? ?? 'active';
                return status != 'archived' &&
                    (pIds.contains(uid) || ownerUid == uid);
              })
              .map((doc) {
                final data = doc.data();
                return {
                  'conversationId': data['conversationId'] as String? ?? doc.id,
                  'name': data['name'] ?? 'Project',
                  'ownerUid': data['ownerUid'] ?? '',
                  'participantIds': data['participantIds'] ?? [uid],
                  'status': data['status'] ?? 'active',
                  'lastMessage': '',
                  'timestamp': data['createdAt'],
                };
              })
              .toList();
          if (!controller.isClosed) {
            controller.add(list);
          }
        },
        onError: (e) {
          debugPrint('⚠️ projects metadata fallback error: $e');
          if (!controller.isClosed) controller.addError(e);
        },
      );
    }

    controller = StreamController<List<Map<String, dynamic>>>(
      onListen: () {
        convSub = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .where('type', isEqualTo: 'project')
            .where('participantIds', arrayContains: uid)
            .snapshots()
            .listen(
          (convSnap) {
            final list = convSnap.docs
                .map((doc) => {'conversationId': doc.id, ...doc.data()})
                .where((doc) => doc['status'] != 'archived')
                .toList();
            list.sort((a, b) {
              final tA = a['timestamp'];
              final tB = b['timestamp'];
              if (tA is Timestamp && tB is Timestamp) {
                return tB.compareTo(tA);
              }
              return 0;
            });
            if (!controller.isClosed) {
              controller.add(list);
            }
          },
          onError: (err) {
            debugPrint(
                '⚠️ conversations stream query failed ($err), gracefully switching to projects metadata stream');
            convSub?.cancel();
            convSub = null;
            startFallback();
          },
        );
      },
      onCancel: () {
        convSub?.cancel();
        projSub?.cancel();
      },
    );

    return controller.stream;
  }

  /// Stream messages in a project conversation.
  Stream<List<ChatMessage>> streamProjectMessages(
    String firmId,
    String conversationId,
  ) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId)
        .collection('messages')
        .orderBy('timestamp', descending: true)
        .limit(100)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return ChatMessage.fromMap(doc.data(), doc.id);
      }).toList();
    });
  }

  /// Send message in a project conversation.
  Future<void> sendProjectMessage({
    required String firmId,
    required String conversationId,
    required String senderId,
    required String senderName,
    required String text,
    List<MessageMention>? mentions,
    MessageReplyTo? replyTo,
    String type = 'text',
    MediaRef? media,
    String? noticeId,
  }) async {
    final msgId = 'msg_${DateTime.now().millisecondsSinceEpoch}';
    final cleanNoticeId = noticeId?.trim();
    final chatMsg = ChatMessage(
      messageId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      timestamp: DateTime.now(),
      type: type,
      mentions: mentions ?? const [],
      replyTo: replyTo,
      media: media,
      noticeId: (cleanNoticeId != null && cleanNoticeId.isNotEmpty)
          ? cleanNoticeId
          : null,
    );

    final WriteBatch batch = _db.batch();
    final msgRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId)
        .collection('messages')
        .doc(msgId);

    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);

    final preview = type == 'image'
        ? (text.isNotEmpty ? '📷 $text' : '📷  Photo')
        : ((cleanNoticeId != null && cleanNoticeId.isNotEmpty && text.trim().isEmpty)
            ? '📌 Shared a notice'
            : text);

    batch.set(msgRef, chatMsg.toMap());
    batch.update(convRef, {
      'lastMessage': preview,
      'lastMessageSender': senderId,
      'lastMessageSenderId': senderId,
      'lastMessageId': msgId,
      'lastMessageAt': FieldValue.serverTimestamp(),
      'timestamp': FieldValue.serverTimestamp(),
    });

    _fanOutMentionsToBatch(
      batch: batch,
      firmId: firmId,
      conversationId: conversationId,
      convRef: convRef,
      msgId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      mentions: mentions,
    );

    await batch.commit();
  }

  /// Update participants in a project group (owner action).
  Future<void> updateProjectParticipants({
    required String firmId,
    required String projectId,
    required String conversationId,
    required List<String> participantIds,
  }) async {
    final WriteBatch batch = _db.batch();
    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);
    final projRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('projects')
        .doc(projectId);

    batch.update(convRef, {'participantIds': participantIds});
    batch.update(projRef, {
      'participantIds': participantIds,
      'memberCount': participantIds.length,
    });

    await batch.commit();
  }

  /// Transfer ownership of a project group.
  Future<void> transferProjectOwnership({
    required String firmId,
    required String projectId,
    required String conversationId,
    required String newOwnerUid,
  }) async {
    final WriteBatch batch = _db.batch();
    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);
    final projRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('projects')
        .doc(projectId);

    batch.update(convRef, {
      'ownerUid': newOwnerUid,
      'participantIds': FieldValue.arrayUnion([newOwnerUid]),
    });
    batch.update(projRef, {
      'ownerUid': newOwnerUid,
      'participantIds': FieldValue.arrayUnion([newOwnerUid]),
    });

    await batch.commit();
  }

  /// Archive a project group when it ends.
  Future<void> archiveProjectGroup({
    required String firmId,
    required String projectId,
    required String conversationId,
  }) async {
    final batch = _db.batch();
    final projRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('projects')
        .doc(projectId);
    final convRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('conversations')
        .doc(conversationId);

    batch.update(projRef, {'status': 'archived'});
    batch.update(convRef, {'status': 'archived'});
    await batch.commit();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ROLE & DEPARTMENT BULK ASSIGNMENTS
  // ══════════════════════════════════════════════════════════════════════════

  /// Update member role ('admin', 'lead', 'employee').
  Future<void> updateMemberRole(
    String firmId,
    String uid,
    MembershipRole newRole,
  ) async {
    final WriteBatch batch = _db.batch();
    final memberRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('members')
        .doc(uid);
    final legacyRef = _db.collection(_membershipsCollection).doc(uid);

    batch.update(memberRef, {'role': newRole.name});
    batch.set(
      legacyRef,
      {
        'firmId': firmId,
        'uid': uid,
        'role': newRole.name,
      },
      SetOptions(merge: true),
    );

    await batch.commit();
    AdminMetricsInvalidator.bump();
    debugPrint('✅ Role for $uid updated to ${newRole.name}');
  }

  /// Assign or unassign department for a single member (admin only).
  Future<void> assignMemberDepartment(
    String firmId,
    String uid,
    String? departmentId,
  ) async {
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    if (currentUid == uid) {
      throw Exception('Admins cannot assign or change their own department.');
    }

    final WriteBatch batch = _db.batch();
    final memberRef = _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('members')
        .doc(uid);
    final legacyRef = _db.collection(_membershipsCollection).doc(uid);

    final memberData = <String, dynamic>{
      'departmentId': (departmentId != null && departmentId.isNotEmpty)
          ? departmentId
          : FieldValue.delete(),
    };
    final legacyData = <String, dynamic>{
      'firmId': firmId,
      'uid': uid,
      'departmentId': (departmentId != null && departmentId.isNotEmpty)
          ? departmentId
          : FieldValue.delete(),
    };

    batch.update(memberRef, memberData);
    batch.set(legacyRef, legacyData, SetOptions(merge: true));

    await batch.commit();
    AdminMetricsInvalidator.bump();
    debugPrint('✅ Member $uid department assigned: $departmentId');
  }

  /// Bulk assign multiple members to a department in batches of at most 500 operations.
  Future<void> bulkAssignDepartment(
    String firmId,
    List<String> uids,
    String? departmentId,
  ) async {
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    // Exclude self if admin is in the list
    final filteredUids = uids.where((u) => u != currentUid).toList();

    const int chunkSize = 250; // Each member takes 2 writes = max 500 ops per batch
    for (int i = 0; i < filteredUids.length; i += chunkSize) {
      final chunk = filteredUids.sublist(
        i,
        i + chunkSize > filteredUids.length ? filteredUids.length : i + chunkSize,
      );

      final WriteBatch batch = _db.batch();
      for (final uid in chunk) {
        final memberRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('members')
            .doc(uid);
        final legacyRef = _db.collection(_membershipsCollection).doc(uid);

        final memberData = <String, dynamic>{
          'departmentId': (departmentId != null && departmentId.isNotEmpty)
              ? departmentId
              : FieldValue.delete(),
        };
        final legacyData = <String, dynamic>{
          'firmId': firmId,
          'uid': uid,
          'departmentId': (departmentId != null && departmentId.isNotEmpty)
              ? departmentId
              : FieldValue.delete(),
        };

        batch.update(memberRef, memberData);
        batch.set(legacyRef, legacyData, SetOptions(merge: true));
      }
      await batch.commit();
    }
    debugPrint('✅ Bulk assigned ${filteredUids.length} members to department $departmentId');
  }

  /// Bulk update roles for multiple members in batches.
  Future<void> bulkUpdateRoles(
    String firmId,
    List<String> uids,
    MembershipRole newRole,
  ) async {
    const int chunkSize = 250;
    for (int i = 0; i < uids.length; i += chunkSize) {
      final chunk = uids.sublist(
        i,
        i + chunkSize > uids.length ? uids.length : i + chunkSize,
      );

      final WriteBatch batch = _db.batch();
      for (final uid in chunk) {
        final memberRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('members')
            .doc(uid);
        final legacyRef = _db.collection(_membershipsCollection).doc(uid);

        batch.update(memberRef, {'role': newRole.name});
        batch.set(
          legacyRef,
          {
            'firmId': firmId,
            'uid': uid,
            'role': newRole.name,
          },
          SetOptions(merge: true),
        );
      }
      await batch.commit();
    }
    debugPrint('✅ Bulk updated ${uids.length} members to role ${newRole.name}');
  }

  /// Assign or remove multiple members from a specific department.
  Future<void> updateDepartmentMembers({
    required String firmId,
    required String deptId,
    required List<String> assignedUids,
    required List<String> unassignedUids,
  }) async {
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    final cleanAssigned = assignedUids.where((u) => u != currentUid).toList();
    final cleanUnassigned = unassignedUids.where((u) => u != currentUid).toList();

    const int chunkSize = 200;
    final allUpdates = [
      ...cleanAssigned.map((u) => {'uid': u, 'dept': deptId}),
      ...cleanUnassigned.map((u) => {'uid': u, 'dept': null}),
    ];

    for (int i = 0; i < allUpdates.length; i += chunkSize) {
      final chunk = allUpdates.sublist(
        i,
        i + chunkSize > allUpdates.length ? allUpdates.length : i + chunkSize,
      );

      final WriteBatch batch = _db.batch();
      for (final item in chunk) {
        final uid = item['uid'] as String;
        final targetDept = item['dept'] as String?;

        final memberRef = _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('members')
            .doc(uid);
        final legacyRef = _db.collection(_membershipsCollection).doc(uid);

        final memberData = <String, dynamic>{
          'departmentId': (targetDept != null && targetDept.isNotEmpty)
              ? targetDept
              : FieldValue.delete(),
        };
        final legacyData = <String, dynamic>{
          'firmId': firmId,
          'uid': uid,
          'departmentId': (targetDept != null && targetDept.isNotEmpty)
              ? targetDept
              : FieldValue.delete(),
        };

        batch.update(memberRef, memberData);
        batch.set(legacyRef, legacyData, SetOptions(merge: true));
      }
      await batch.commit();
    }
    debugPrint(
      '✅ Updated department $deptId members: +${cleanAssigned.length}, -${cleanUnassigned.length}',
    );
  }

  /// Stream single firm member document in real time.
  Stream<DocumentSnapshot<Map<String, dynamic>>> streamMember(
    String firmId,
    String uid,
  ) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('members')
        .doc(uid)
        .snapshots();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CHAT POLISH FEATURES (PHASE 1)
  // ══════════════════════════════════════════════════════════════════════════

  DateTime? _lastPresenceUpdate;
  String? _lastPresenceFirmId;

  /// Update user last-seen presence in Firms/{firmId}/presence/{uid}.
  /// Throttled to at most once every 5 minutes while active, plus on app lifecycle changes.
  Future<void> updatePresence({
    required String firmId,
    required String uid,
    bool force = false,
  }) async {
    final now = DateTime.now();
    if (!force &&
        _lastPresenceFirmId == firmId &&
        _lastPresenceUpdate != null &&
        now.difference(_lastPresenceUpdate!).inMinutes < 5) {
      return;
    }
    _lastPresenceUpdate = now;
    _lastPresenceFirmId = firmId;

    try {
      await _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('presence')
          .doc(uid)
          .set({
        'uid': uid,
        'lastSeenAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Notice: presence update error: $e');
    }
  }

  /// Stream a single user's presence document (used in chat headers and profile screens).
  /// Never streams the entire directory's presence.
  Stream<UserPresence?> streamPresence(String firmId, String uid) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('presence')
        .doc(uid)
        .snapshots()
        .map((doc) => doc.exists ? UserPresence.fromFirestore(doc) : null);
  }

  /// Update transient typing indicator in .../typing/{uid}.
  /// Written at most once every 3 to 4 seconds while active.
  Future<void> setTypingStatus({
    String? firmId,
    required String conversationId,
    required String uid,
    required String userName,
    required bool isTyping,
  }) async {
    try {
      final typingRef = (firmId != null && firmId.isNotEmpty)
          ? _db
              .collection(_firmsCollection)
              .doc(firmId)
              .collection('conversations')
              .doc(conversationId)
              .collection('typing')
              .doc(uid)
          : _db
              .collection(_conversationCollection)
              .doc(conversationId)
              .collection('typing')
              .doc(uid);

      if (isTyping) {
        await typingRef.set({
          'userName': userName,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        await typingRef.delete();
      }
    } catch (e) {
      debugPrint('Notice: typing status error: $e');
    }
  }

  /// Stream active typing indicators for conversations with <= 10 participants.
  Stream<List<TypingIndicatorStatus>> streamTyping({
    String? firmId,
    required String conversationId,
  }) {
    final typingCollection = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('typing')
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection('typing');

    return typingCollection.snapshots().map((snapshot) {
      return snapshot.docs
          .map((d) => TypingIndicatorStatus.fromFirestore(d))
          .where((t) => t.isActive)
          .toList();
    });
  }

  /// Write read pointer to .../reads/{uid}.
  /// Resets unseen count and clears hasMention flag.
  Future<void> markReadPointer({
    String? firmId,
    required String conversationId,
    required String uid,
    required String lastMessageId,
  }) async {
    try {
      final readsRef = (firmId != null && firmId.isNotEmpty)
          ? _db
              .collection(_firmsCollection)
              .doc(firmId)
              .collection('conversations')
              .doc(conversationId)
              .collection('reads')
              .doc(uid)
          : _db
              .collection(_conversationCollection)
              .doc(conversationId)
              .collection('reads')
              .doc(uid);

      final WriteBatch batch = _db.batch();
      batch.set(
        readsRef,
        {
          'lastReadMessageId': lastMessageId,
          'lastReadAt': FieldValue.serverTimestamp(),
          'hasMention': false,
        },
        SetOptions(merge: true),
      );

      // If direct chat, also reset user preview unseenCount
      if (firmId == null || firmId.isEmpty) {
        final userConvRef = _db
            .collection(_userCollection)
            .doc(uid)
            .collection(_userConvSubcollection)
            .doc(conversationId);

        batch.set(
          userConvRef,
          {
            'unseenCount': 0,
            'lastReadTimestamp': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }

      await batch.commit();
    } catch (e) {
      debugPrint('Notice: markReadPointer error: $e');
    }
  }

  /// Stream all read pointers in a conversation for read ticks and "Seen by N".
  Stream<Map<String, ReadPointer>> streamReadPointers({
    String? firmId,
    required String conversationId,
  }) {
    final readsCollection = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('reads')
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection('reads');

    return readsCollection.snapshots().map((snapshot) {
      final Map<String, ReadPointer> map = {};
      for (final doc in snapshot.docs) {
        map[doc.id] = ReadPointer.fromFirestore(doc);
      }
      return map;
    });
  }

  /// Stream whether current user has an unseen mention in this conversation.
  Stream<bool> streamHasMention({
    String? firmId,
    required String conversationId,
    required String uid,
  }) {
    final readDoc = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('reads')
            .doc(uid)
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection('reads')
            .doc(uid);

    return readDoc.snapshots().map((snapshot) {
      return snapshot.data()?['hasMention'] == true;
    });
  }

  /// Pin a message to the conversation master doc (capped at 3).
  Future<void> pinMessage({
    String? firmId,
    required String conversationId,
    required PinnedMessage pin,
  }) async {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    await _db.runTransaction((transaction) async {
      final snapshot = await transaction.get(convRef);
      final data = snapshot.data() ?? {};
      final rawPinned = (data['pinned'] as List<dynamic>?) ?? [];
      final List<Map<String, dynamic>> pinnedList = rawPinned
          .whereType<Map<String, dynamic>>()
          .toList();

      pinnedList.removeWhere((p) => p['messageId'] == pin.messageId);
      pinnedList.insert(0, pin.toMap());
      if (pinnedList.length > 3) {
        pinnedList.removeRange(3, pinnedList.length);
      }

      if (!snapshot.exists) {
        transaction.set(
          convRef,
          {
            'type': conversationId == 'all_staff'
                ? 'allStaff'
                : (conversationId == firmId ? 'general' : 'general'),
            'pinned': pinnedList,
            'timestamp': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      } else {
        transaction.update(convRef, {'pinned': pinnedList});
      }
    });
  }

  /// Remove a pinned message from the conversation master doc.
  Future<void> unpinMessage({
    String? firmId,
    required String conversationId,
    required String messageId,
  }) async {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    await _db.runTransaction((transaction) async {
      final snapshot = await transaction.get(convRef);
      if (!snapshot.exists) return;
      final data = snapshot.data() ?? {};
      final rawPinned = (data['pinned'] as List<dynamic>?) ?? [];
      final List<Map<String, dynamic>> pinnedList = rawPinned
          .whereType<Map<String, dynamic>>()
          .toList();

      pinnedList.removeWhere((p) => p['messageId'] == messageId);
      transaction.update(convRef, {'pinned': pinnedList});
    });
  }

  /// Stream pinned messages banner list from the conversation doc.
  Stream<List<PinnedMessage>> streamPinnedMessages({
    String? firmId,
    required String conversationId,
  }) {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    return convRef.snapshots().map((snapshot) {
      final data = snapshot.data() ?? {};
      final rawPinned = (data['pinned'] as List<dynamic>?) ?? [];
      return rawPinned
          .whereType<Map<String, dynamic>>()
          .map((m) => PinnedMessage.fromMap(m))
          .where((p) => !p.isExpired)
          .toList();
    });
  }

  /// Edit an existing message (allowed only by sender).
  Future<void> editMessage({
    String? firmId,
    required String conversationId,
    required String messageId,
    required String newText,
  }) async {
    final msgRef = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
            .doc(messageId)
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection)
            .doc(messageId);

    final tokens = SearchTokenUtil.generateTokens(text: newText);
    await msgRef.update({
      'text': newText,
      'content': newText,
      'editedAt': FieldValue.serverTimestamp(),
      'searchTokens': tokens,
    });
  }

  /// Delete a message as a tombstone (allowed only by sender).
  Future<void> deleteMessage({
    String? firmId,
    required String conversationId,
    required String messageId,
  }) async {
    final msgRef = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
            .doc(messageId)
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection)
            .doc(messageId);

    await msgRef.update({
      'text': '',
      'content': '',
      'deleted': true,
      'editedAt': FieldValue.serverTimestamp(),
      'searchTokens': <String>[],
    });
  }

  /// Fixed 6-emoji set supported for lightweight chat reactions.
  static const List<String> allowedChatReactions = <String>[
    '👍',
    '❤️',
    '😂',
    '😮',
    '🎉',
    '🙏',
  ];

  /// Toggle a reaction on a chat message for [uid] in 1 write with 0 extra reads.
  /// Leaves parent conversation docs untouched to avoid extra fan-out writes.
  Future<void> toggleMessageReaction({
    String? firmId,
    required String conversationId,
    required String messageId,
    required String uid,
    required String emoji,
    String? currentReaction,
  }) async {
    if (uid.isEmpty || !allowedChatReactions.contains(emoji)) return;

    final msgRef = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
            .doc(messageId)
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection)
            .doc(messageId);

    final fieldKey = 'reactions.$uid';
    if (currentReaction == emoji) {
      await msgRef.update({fieldKey: FieldValue.delete()});
    } else {
      await msgRef.update({fieldKey: emoji});
    }
  }

  /// Stream messages in paged chunks of about 30 messages, ordered newest first.
  Stream<QuerySnapshot<Map<String, dynamic>>> streamMessagesQuery({
    String? firmId,
    required String conversationId,
    int limit = 50,
  }) {
    final collection = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection);

    return collection
        .orderBy('timestamp', descending: true)
        .limit(limit)
        .snapshots(includeMetadataChanges: true);
  }

  /// Load older messages beyond the initial 30 for infinite scroll pagination.
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> loadOlderMessagesQuery({
    String? firmId,
    required String conversationId,
    required DocumentSnapshot lastVisibleDoc,
    int limit = 30,
  }) async {
    final collection = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection);

    final snapshot = await collection
        .orderBy('timestamp', descending: true)
        .startAfterDocument(lastVisibleDoc)
        .limit(limit)
        .get();

    return snapshot.docs;
  }

  /// Fetch participants eligible for @mentions in a conversation.
  Future<List<Map<String, String>>> getConversationParticipants({
    String? firmId,
    required String conversationId,
    String? conversationType,
    String? departmentId,
  }) async {
    final List<Map<String, String>> participants = [];
    final Set<String> seenUids = {};

    try {
      if (firmId != null && firmId.isNotEmpty) {
        // Pre-fetch firm members subcollection (primary source of truth)
        QuerySnapshot<Map<String, dynamic>>? membersSnapshot;
        try {
          membersSnapshot = await _db
              .collection(_firmsCollection)
              .doc(firmId)
              .collection('members')
              .get();
        } catch (e) {
          debugPrint('Notice: Error fetching firm members subcollection: $e');
        }

        final Map<String, Map<String, String>> memberDirectory = {};
        if (membersSnapshot != null) {
          for (final doc in membersSnapshot.docs) {
            final data = doc.data();
            if (data['status'] == 'revoked') continue;
            String name = (data['name'] as String? ?? '').trim();
            if (name.isEmpty) name = (data['displayName'] as String? ?? '').trim();
            String email = (data['email'] as String? ?? '').trim();
            if (name.isEmpty && email.isNotEmpty) {
              name = email.split('@').first.trim();
            }
            final dept = (data['departmentId'] as String? ?? '').trim();
            final avatarUrl = (data['avatarUrl'] as String? ??
                    data['image'] as String? ??
                    '')
                .trim();
            memberDirectory[doc.id] = {
              'uid': doc.id,
              'name': name,
              'email': email,
              'departmentId': dept,
              'avatarUrl': avatarUrl,
            };
          }
        }

        if (conversationType == 'department') {
          // Resolve departmentId from param, conversation doc, or conversationId
          String? resolvedDeptId = departmentId;
          if (resolvedDeptId == null || resolvedDeptId.isEmpty) {
            final convDoc = await _db
                .collection(_firmsCollection)
                .doc(firmId)
                .collection('conversations')
                .doc(conversationId)
                .get();
            resolvedDeptId = convDoc.data()?['departmentId'] as String?;
            if ((resolvedDeptId == null || resolvedDeptId.isEmpty) &&
                conversationId != firmId &&
                conversationId != 'general' &&
                conversationId != 'all_staff') {
              resolvedDeptId = conversationId;
            }
          }

          // Check department document for headUid
          String? deptHeadUid;
          if (resolvedDeptId != null && resolvedDeptId.isNotEmpty) {
            try {
              final deptDoc = await _db
                  .collection(_firmsCollection)
                  .doc(firmId)
                  .collection('departments')
                  .doc(resolvedDeptId)
                  .get();
              if (deptDoc.exists) {
                deptHeadUid = deptDoc.data()?['headUid'] as String?;
              }
            } catch (_) {}
          }

          // Add department members and department head
          for (final entry in memberDirectory.entries) {
            final uid = entry.key;
            final info = entry.value;
            final isDeptMember = resolvedDeptId != null && info['departmentId'] == resolvedDeptId;
            final isDeptHead = deptHeadUid != null && uid == deptHeadUid;

            if (isDeptMember || isDeptHead) {
              seenUids.add(uid);
              participants.add({
                'uid': uid,
                'name': info['name']!.isNotEmpty ? info['name']! : 'Colleague',
                'email': info['email'] ?? '',
                'avatarUrl': info['avatarUrl'] ?? '',
              });
            }
          }

          // Fallback: If headUid not in membersDirectory, fetch from Users
          if (deptHeadUid != null && deptHeadUid.isNotEmpty && !seenUids.contains(deptHeadUid)) {
            try {
              final uDoc = await _db.collection(_userCollection).doc(deptHeadUid).get();
              if (uDoc.exists) {
                final uData = uDoc.data() ?? {};
                String name = (uData['name'] as String? ?? '').trim();
                String email = (uData['email'] as String? ?? '').trim();
                if (name.isEmpty && email.isNotEmpty) name = email.split('@').first.trim();
                seenUids.add(deptHeadUid);
                participants.add({
                  'uid': deptHeadUid,
                  'name': name.isNotEmpty ? name : 'Lead',
                  'email': email,
                });
              }
            } catch (_) {}
          }
        } else if (conversationType == 'project') {
          // Project participants: read participantIds and ownerUid
          final convDoc = await _db
              .collection(_firmsCollection)
              .doc(firmId)
              .collection('conversations')
              .doc(conversationId)
              .get();

          List<String> pIds = (convDoc.data()?['participantIds'] as List<dynamic>?)
                  ?.map((e) => e.toString())
                  .toList() ??
              [];
          final ownerUid = convDoc.data()?['ownerUid'] as String?;

          if (pIds.isEmpty) {
            final projDoc = await _db
                .collection(_firmsCollection)
                .doc(firmId)
                .collection('projects')
                .doc(conversationId)
                .get();
            pIds = (projDoc.data()?['participantIds'] as List<dynamic>?)
                    ?.map((e) => e.toString())
                    .toList() ??
                [];
          }

          if (ownerUid != null && ownerUid.isNotEmpty && !pIds.contains(ownerUid)) {
            pIds.add(ownerUid);
          }

          for (final pUid in pIds) {
            if (seenUids.contains(pUid)) continue;
            final fromDir = memberDirectory[pUid];
            String name = fromDir?['name'] ?? '';
            String email = fromDir?['email'] ?? '';
            String avatarUrl = fromDir?['avatarUrl'] ?? '';
            if (name.isEmpty || name == 'Colleague') {
              try {
                final userDoc = await _db.collection(_userCollection).doc(pUid).get();
                if (userDoc.exists) {
                  final uData = userDoc.data() ?? {};
                  name = (uData['name'] as String? ?? '').trim();
                  email = (uData['email'] as String? ?? '').trim();
                  if (avatarUrl.isEmpty) {
                    avatarUrl = (uData['avatarUrl'] as String? ??
                            uData['image'] as String? ??
                            '')
                        .trim();
                  }
                  if (name.isEmpty && email.isNotEmpty) name = email.split('@').first.trim();
                }
              } catch (_) {}
            }
            if (name.isEmpty) name = 'Colleague';
            seenUids.add(pUid);
            participants.add({
              'uid': pUid,
              'name': name,
              'email': email,
              'avatarUrl': avatarUrl,
            });
          }
        } else {
          // General team chat or all-staff channel: all active members of the firm
          for (final entry in memberDirectory.entries) {
            final uid = entry.key;
            final info = entry.value;
            seenUids.add(uid);
            participants.add({
              'uid': uid,
              'name': info['name']!.isNotEmpty ? info['name']! : 'Colleague',
              'email': info['email'] ?? '',
              'avatarUrl': info['avatarUrl'] ?? '',
            });
          }

          // Fallback 1: Query Users collection where firmIds contains firmId
          if (participants.isEmpty) {
            try {
              final usersSnap = await _db
                  .collection(_userCollection)
                  .where('firmIds', arrayContains: firmId)
                  .get();
              for (final doc in usersSnap.docs) {
                if (seenUids.contains(doc.id)) continue;
                final data = doc.data();
                String name = (data['name'] as String? ?? '').trim();
                String email = (data['email'] as String? ?? '').trim();
                if (name.isEmpty && email.isNotEmpty) name = email.split('@').first.trim();
                if (name.isEmpty) name = 'Colleague';
                seenUids.add(doc.id);
                participants.add({'uid': doc.id, 'name': name, 'email': email});
              }
            } catch (e) {
              debugPrint('Notice: Error querying Users by firmIds: $e');
            }
          }

          // Fallback 2: Query Memberships collection (gracefully catch permission errors)
          if (participants.isEmpty) {
            try {
              final legacySnap = await _db
                  .collection(_membershipsCollection)
                  .where('firmId', isEqualTo: firmId)
                  .get();
              for (final doc in legacySnap.docs) {
                final data = doc.data();
                if (data['status'] == 'revoked') continue;
                final uid = (data['uid'] as String? ?? doc.id);
                if (seenUids.contains(uid)) continue;
                String name = (data['name'] as String? ?? '').trim();
                String email = (data['email'] as String? ?? '').trim();
                if (name.isEmpty && email.isNotEmpty) name = email.split('@').first.trim();
                if (name.isEmpty) name = 'Colleague';
                seenUids.add(uid);
                participants.add({'uid': uid, 'name': name, 'email': email});
              }
            } catch (e) {
              debugPrint('Notice: Error querying Memberships fallback: $e');
            }
          }
        }

        // Post-process: resolve actual names from Users doc for any participant whose name is missing or 'Colleague'
        for (var i = 0; i < participants.length; i++) {
          final p = participants[i];
          final currentName = p['name'] ?? '';
          if (currentName.isEmpty || currentName == 'Colleague') {
            try {
              final uDoc = await _db.collection(_userCollection).doc(p['uid']).get();
              if (uDoc.exists) {
                final uData = uDoc.data() ?? {};
                String realName = (uData['name'] as String? ?? '').trim();
                String email = (uData['email'] as String? ?? '').trim();
                if (realName.isEmpty && email.isNotEmpty) {
                  realName = email.split('@').first.trim();
                }
                if (realName.isNotEmpty) {
                  participants[i] = {
                    'uid': p['uid']!,
                    'name': realName,
                    'email': email.isNotEmpty ? email : (p['email'] ?? ''),
                  };
                }
              }
            } catch (_) {}
          }
        }
      } else {
        // Direct chat participants from conversation doc
        final convDoc = await _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .get();
        final members = (convDoc.data()?['members'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            [];

        for (final mUid in members) {
          try {
            final userDoc = await _db.collection(_userCollection).doc(mUid).get();
            final uData = userDoc.data() ?? {};
            String name = (uData['name'] as String? ?? '').trim();
            final email = (uData['email'] as String? ?? '').trim();
            if (name.isEmpty && email.isNotEmpty) name = email.split('@').first.trim();
            participants.add({
              'uid': mUid,
              'name': name.isNotEmpty ? name : 'Colleague',
              'email': email,
            });
          } catch (_) {
            participants.add({'uid': mUid, 'name': 'Colleague', 'email': ''});
          }
        }
      }
    } catch (e) {
      debugPrint('Notice: getConversationParticipants error: $e');
    }

    // Sort alphabetically by name
    participants.sort((a, b) => (a['name'] ?? '').toLowerCase().compareTo((b['name'] ?? '').toLowerCase()));
    return participants;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // PART A: MESSAGE SEARCH (INSIDE ONE CHAT)
  // ══════════════════════════════════════════════════════════════════════════

  /// Server search within a single conversation using searchTokens array-contains.
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> searchMessagesServer({
    String? firmId,
    required String conversationId,
    required String queryWord,
    DocumentSnapshot? lastVisibleDoc,
    int limit = 20,
  }) async {
    final collection = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection);

    Query<Map<String, dynamic>> q = collection
        .where('searchTokens', arrayContains: queryWord.toLowerCase().trim())
        .orderBy('timestamp', descending: true);

    if (lastVisibleDoc != null) {
      q = q.startAfterDocument(lastVisibleDoc);
    }

    final snap = await q.limit(limit).get();
    return snap.docs;
  }

  /// Paged read of older message history for Stage 3 client-side substring search.
  /// Hard capped per session to respect Free Tier read budget.
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> searchOlderMessagesHistory({
    String? firmId,
    required String conversationId,
    DocumentSnapshot? lastVisibleDoc,
    int limit = 50,
  }) async {
    final collection = (firmId != null && firmId.isNotEmpty)
        ? _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('conversations')
            .doc(conversationId)
            .collection('messages')
        : _db
            .collection(_conversationCollection)
            .doc(conversationId)
            .collection(_messagesSubcollection);

    Query<Map<String, dynamic>> q = collection.orderBy('timestamp', descending: true);
    if (lastVisibleDoc != null) {
      q = q.startAfterDocument(lastVisibleDoc);
    }

    final snap = await q.limit(limit).get();
    return snap.docs;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // PART B: MENTIONS INBOX & PUSH GROUNDWORK
  // ══════════════════════════════════════════════════════════════════════════

  /// Stream unread mentions inbox items for the current user.
  Stream<QuerySnapshot<Map<String, dynamic>>> streamUnreadMentions({
    required String firmId,
    required String uid,
    int limit = 15,
  }) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('mentions')
        .doc(uid)
        .collection('items')
        .where('read', isEqualTo: false)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots();
  }

  /// Stream all mentions inbox items for the Mentions screen.
  Stream<QuerySnapshot<Map<String, dynamic>>> streamMentionsInbox({
    required String firmId,
    required String uid,
    int limit = 50,
  }) {
    return _db
        .collection(_firmsCollection)
        .doc(firmId)
        .collection('mentions')
        .doc(uid)
        .collection('items')
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots();
  }

  /// Mark a mention inbox item as read.
  Future<void> markMentionItemRead({
    required String firmId,
    required String uid,
    required String messageId,
  }) async {
    try {
      await _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('mentions')
          .doc(uid)
          .collection('items')
          .doc(messageId)
          .update({'read': true});
    } catch (e) {
      debugPrint('Notice markMentionItemRead: $e');
    }
  }

  /// Register client device token for push notification groundwork.
  Future<void> registerDeviceToken({
    required String uid,
    required String token,
    String platform = 'android',
  }) async {
    try {
      await _db
          .collection(_userCollection)
          .doc(uid)
          .collection('devices')
          .doc(token)
          .set({
        'token': token,
        'platform': platform,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Notice registerDeviceToken: $e');
    }
  }

  /// Remove device token on sign out.
  Future<void> unregisterDeviceToken({
    required String uid,
    required String token,
  }) async {
    try {
      await _db
          .collection(_userCollection)
          .doc(uid)
          .collection('devices')
          .doc(token)
          .delete();
    } catch (e) {
      debugPrint('Notice unregisterDeviceToken: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CHAT IMAGES
  // ══════════════════════════════════════════════════════════════════════════

  /// Send an image message in any conversation (direct or group).
  Future<String> sendImageMessage({
    String? firmId,
    required String conversationId,
    required String senderId,
    required String senderName,
    required MediaRef media,
    String caption = '',
    List<MessageMention>? mentions,
    MessageReplyTo? replyTo,
    String? receiverId, // for direct chat preview fan-out
    String kind = 'direct', // 'direct', 'department', 'project', 'allStaff', 'general'
  }) async {
    final msgId = 'img_${DateTime.now().millisecondsSinceEpoch}';
    final chatMsg = ChatMessage(
      messageId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: caption,
      timestamp: DateTime.now(),
      type: 'image',
      media: media,
      mentions: mentions ?? const [],
      replyTo: replyTo,
      searchTokens: caption.isNotEmpty ? SearchTokenUtil.generateTokens(text: caption, poll: null) : const [],
    );

    final WriteBatch batch = _db.batch();
    final preview = caption.isNotEmpty ? '📷 $caption' : '📷  Photo';

    if (firmId != null && firmId.isNotEmpty && kind != 'direct') {
      final convRef = _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('conversations')
          .doc(conversationId);
      final msgRef = convRef.collection('messages').doc(msgId);

      batch.set(msgRef, chatMsg.toMap());
      batch.set(convRef, {
        'lastMessage': preview,
        'lastMessageSender': senderId,
        'lastMessageSenderId': senderId,
        'lastMessageId': msgId,
        'lastMessageAt': FieldValue.serverTimestamp(),
        'timestamp': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      if (mentions != null && mentions.isNotEmpty) {
        _fanOutMentionsToBatch(
          batch: batch,
          firmId: firmId,
          conversationId: conversationId,
          convRef: convRef,
          msgId: msgId,
          senderId: senderId,
          senderName: senderName,
          text: caption,
          mentions: mentions,
        );
      }
    } else {
      // Direct message / general conversation collection
      final convRef = _db.collection(_conversationCollection).doc(conversationId);
      final msgRef = convRef.collection(_messagesSubcollection).doc(msgId);

      batch.set(msgRef, chatMsg.toMap());
      batch.update(convRef, {
        'lastMessage': preview,
        'lastMessageSender': senderId,
        'lastMessageSenderId': senderId,
        'lastMessageId': msgId,
        'lastMessageAt': FieldValue.serverTimestamp(),
        'timestamp': FieldValue.serverTimestamp(),
      });

      // Sender conversation preview
      batch.set(
        _db.collection(_userCollection).doc(senderId).collection(_userConvSubcollection).doc(conversationId),
        {
          'lastMessage': preview,
          'timestamp': FieldValue.serverTimestamp(),
          'lastMessageAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      // Receiver conversation preview
      if (receiverId != null && receiverId.isNotEmpty) {
        batch.set(
          _db.collection(_userCollection).doc(receiverId).collection(_userConvSubcollection).doc(conversationId),
          {
            'lastMessage': preview,
            'timestamp': FieldValue.serverTimestamp(),
            'lastMessageAt': FieldValue.serverTimestamp(),
            'unseenCount': FieldValue.increment(1),
          },
          SetOptions(merge: true),
        );
      }
    }

    await batch.commit();
    return msgId;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // PART C: POLLS IN GROUP CHATS
  // ══════════════════════════════════════════════════════════════════════════

  /// Create a new poll message in a group conversation.
  Future<String> createPollMessage({
    String? firmId,
    required String conversationId,
    required String senderId,
    required String senderName,
    required PollModel poll,
  }) async {
    final msgId = 'poll_${DateTime.now().millisecondsSinceEpoch}';
    final chatMsg = ChatMessage(
      messageId: msgId,
      senderId: senderId,
      senderName: senderName,
      text: poll.question,
      timestamp: DateTime.now(),
      type: 'poll',
      poll: poll,
      searchTokens: SearchTokenUtil.generateTokens(text: poll.question, poll: poll),
    );

    final WriteBatch batch = _db.batch();
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db.collection(_firmsCollection).doc(firmId).collection('conversations').doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    final msgRef = convRef.collection('messages').doc(msgId);

    batch.set(msgRef, chatMsg.toMap());
    batch.set(convRef, {
      'lastMessage': '📊 Poll: ${poll.question}',
      'lastMessageSender': senderId,
      'lastMessageSenderId': senderId,
      'lastMessageId': msgId,
      'lastMessageAt': FieldValue.serverTimestamp(),
      'timestamp': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    await batch.commit();
    return msgId;
  }

  /// Cast or update a vote on a poll.
  Future<void> castPollVote({
    String? firmId,
    required String conversationId,
    required String pollMessageId,
    required String uid,
    required List<String> optionIds,
  }) async {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db.collection(_firmsCollection).doc(firmId).collection('conversations').doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    final voteRef = convRef
        .collection('messages')
        .doc(pollMessageId)
        .collection('votes')
        .doc(uid);

    await voteRef.set({
      'optionIds': optionIds,
      'votedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Compute tallies per option using Firestore count() aggregate queries.
  Future<Map<String, int>> getPollOptionCounts({
    String? firmId,
    required String conversationId,
    required String pollMessageId,
    required List<String> optionIds,
  }) async {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db.collection(_firmsCollection).doc(firmId).collection('conversations').doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    final votesCol = convRef.collection('messages').doc(pollMessageId).collection('votes');
    final Map<String, int> counts = {};

    for (final optId in optionIds) {
      try {
        final aggregate = await votesCol.where('optionIds', arrayContains: optId).count().get();
        counts[optId] = aggregate.count ?? 0;
      } catch (e) {
        counts[optId] = 0;
      }
    }

    return counts;
  }

  /// Real-time stream of the current user's vote document on a poll.
  Stream<DocumentSnapshot<Map<String, dynamic>>> streamUserPollVote({
    String? firmId,
    required String conversationId,
    required String pollMessageId,
    required String uid,
  }) {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db.collection(_firmsCollection).doc(firmId).collection('conversations').doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    return convRef
        .collection('messages')
        .doc(pollMessageId)
        .collection('votes')
        .doc(uid)
        .snapshots();
  }

  /// Load voter documents on-demand for "View Votes" bottom sheet.
  Future<List<Map<String, dynamic>>> loadPollVoters({
    String? firmId,
    required String conversationId,
    required String pollMessageId,
  }) async {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db.collection(_firmsCollection).doc(firmId).collection('conversations').doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    final snap = await convRef.collection('messages').doc(pollMessageId).collection('votes').get();
    return snap.docs.map((doc) => {'uid': doc.id, ...doc.data()}).toList();
  }

  /// Close a poll (sets closedAt timestamp).
  Future<void> closePoll({
    String? firmId,
    required String conversationId,
    required String pollMessageId,
  }) async {
    final convRef = (firmId != null && firmId.isNotEmpty)
        ? _db.collection(_firmsCollection).doc(firmId).collection('conversations').doc(conversationId)
        : _db.collection(_conversationCollection).doc(conversationId);

    final msgRef = convRef.collection('messages').doc(pollMessageId);
    await msgRef.update({
      'poll.closedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Fetch open group polls across channels accessible to [uid] that have not
  /// yet been voted on by [uid], bounded for Spark-tier efficiency.
  Future<List<AwaitingPollItem>> fetchAwaitingPolls({
    required String firmId,
    required String uid,
    String? departmentId,
    int limit = 5,
  }) async {
    if (firmId.isEmpty || uid.isEmpty) return const [];

    final channels = <({
      String id,
      String title,
      String kind,
      String? departmentId,
    })>[
      (id: 'general', title: 'Team Chat', kind: 'general', departmentId: null),
      (id: 'all_staff', title: '#all-staff', kind: 'allStaff', departmentId: null),
    ];

    if (departmentId != null && departmentId.isNotEmpty) {
      try {
        final deptDoc = await _db
            .collection(_firmsCollection)
            .doc(firmId)
            .collection('departments')
            .doc(departmentId)
            .get();
        final data = deptDoc.data();
        final convId = data?['conversationId'] as String?;
        final deptName = data?['name'] as String? ?? 'Department';
        if (convId != null && convId.isNotEmpty) {
          channels.add((
            id: convId,
            title: deptName,
            kind: 'department',
            departmentId: departmentId,
          ));
        }
      } catch (_) {}
    }

    try {
      final projSnap = await _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('conversations')
          .where('type', isEqualTo: 'project')
          .where('participantIds', arrayContains: uid)
          .limit(3)
          .get();
      for (final doc in projSnap.docs) {
        final data = doc.data();
        if (data['status'] == 'archived') continue;
        channels.add((
          id: doc.id,
          title: data['name'] as String? ?? 'Project',
          kind: 'project',
          departmentId: null,
        ));
      }
    } catch (_) {}

    final convCol =
        _db.collection(_firmsCollection).doc(firmId).collection('conversations');

    final candidates = <AwaitingPollItem>[];
    await Future.wait(channels.map((ch) async {
      try {
        final msgSnap = await convCol
            .doc(ch.id)
            .collection('messages')
            .where('type', isEqualTo: 'poll')
            .limit(5)
            .get();
        for (final doc in msgSnap.docs) {
          final msg = ChatMessage.fromMap(doc.data(), doc.id);
          if (msg.deleted || msg.poll == null || msg.poll!.isClosed) continue;
          candidates.add(AwaitingPollItem(
            firmId: firmId,
            conversationId: ch.id,
            channelTitle: ch.title,
            channelKind: ch.kind,
            departmentId: ch.departmentId,
            messageId: msg.messageId,
            senderName: msg.senderName,
            timestamp: msg.timestamp,
            poll: msg.poll!,
          ));
        }
      } catch (_) {}
    }));

    if (candidates.isEmpty) return const [];

    final awaiting = <AwaitingPollItem>[];
    await Future.wait(candidates.map((item) async {
      try {
        final voteDoc = await convCol
            .doc(item.conversationId)
            .collection('messages')
            .doc(item.messageId)
            .collection('votes')
            .doc(uid)
            .get();
        if (!voteDoc.exists) {
          awaiting.add(item);
        }
      } catch (_) {}
    }));

    awaiting.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return awaiting.take(limit).toList();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // PROJECT GROUP REPORTS
  // ══════════════════════════════════════════════════════════════════════════

  CollectionReference<Map<String, dynamic>> _projectReportsRef(
    String firmId,
    String projectId,
  ) =>
      _db
          .collection(_firmsCollection)
          .doc(firmId)
          .collection('projects')
          .doc(projectId)
          .collection('reports');

  /// Stream saved reports for a project group, newest first.
  Stream<List<ProjectReport>> streamProjectReports({
    required String firmId,
    required String projectId,
  }) {
    return _projectReportsRef(firmId, projectId)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map(
                (doc) => ProjectReport.fromFirestore(
                  doc,
                  firmId: firmId,
                  projectId: projectId,
                ),
              )
              .toList(),
        );
  }

  /// Save a newly generated/edited project report to Firestore.
  Future<String> saveProjectReport({
    required String firmId,
    required String projectId,
    required String mode,
    required String content,
    required DateTime dateFrom,
    required DateTime dateTo,
    required int messageCount,
    required int participantCount,
    required int pollCount,
    required String createdBy,
  }) async {
    final docRef = _projectReportsRef(firmId, projectId).doc();
    await docRef.set({
      'mode': mode == 'minutes' ? 'minutes' : 'progress',
      'content': content,
      'dateFrom': Timestamp.fromDate(dateFrom),
      'dateTo': Timestamp.fromDate(dateTo),
      'messageCount': messageCount,
      'participantCount': participantCount,
      'pollCount': pollCount,
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return docRef.id;
  }

  /// Update an existing saved project report's content.
  Future<void> updateProjectReport({
    required String firmId,
    required String projectId,
    required String reportId,
    required String content,
  }) async {
    await _projectReportsRef(firmId, projectId).doc(reportId).update({
      'content': content,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Delete a saved project report.
  Future<void> deleteProjectReport({
    required String firmId,
    required String projectId,
    required String reportId,
  }) async {
    await _projectReportsRef(firmId, projectId).doc(reportId).delete();
  }
}
