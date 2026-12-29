import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/active_chat_selection.dart';
import '../../services/db_service.dart';
import '../firm/providers.dart';

/// Preserves the Admin Web user's place across Admin Hub <-> Team Chat transitions:
/// - [lastAdminRoute]: exact `/admin/*` page (including query filters) to return to
/// - [activeWorkspaceTab]: selected workspace section in Team Chat (`1` = Messages default)
/// - [activeChat]: last open channel, project group, or direct message conversation
@immutable
class AdminWorkspaceNavState {
  final String lastAdminRoute;
  final int activeWorkspaceTab;
  final ActiveChatSelection? activeChat;

  const AdminWorkspaceNavState({
    this.lastAdminRoute = '/admin/dashboard',
    this.activeWorkspaceTab = 1,
    this.activeChat,
  });

  AdminWorkspaceNavState copyWith({
    String? lastAdminRoute,
    int? activeWorkspaceTab,
    ActiveChatSelection? activeChat,
    bool clearActiveChat = false,
  }) {
    return AdminWorkspaceNavState(
      lastAdminRoute: lastAdminRoute ?? this.lastAdminRoute,
      activeWorkspaceTab: activeWorkspaceTab ?? this.activeWorkspaceTab,
      activeChat: clearActiveChat ? null : (activeChat ?? this.activeChat),
    );
  }
}

class AdminWorkspaceNavNotifier extends StateNotifier<AdminWorkspaceNavState> {
  AdminWorkspaceNavNotifier() : super(const AdminWorkspaceNavState());

  /// Records the last visited Admin Hub route (ignoring `/admin/chat` itself).
  void recordAdminRoute(String route) {
    final trimmed = route.trim();
    if (trimmed.isEmpty ||
        !trimmed.startsWith('/admin') ||
        trimmed.startsWith('/admin/chat')) {
      return;
    }
    if (state.lastAdminRoute != trimmed) {
      state = state.copyWith(lastAdminRoute: trimmed);
    }
  }

  void setWorkspaceTab(int tabIndex) {
    if (tabIndex < 0 || tabIndex > 4) return;
    if (state.activeWorkspaceTab != tabIndex) {
      state = state.copyWith(activeWorkspaceTab: tabIndex);
    }
  }

  void setActiveChat(
    ActiveChatSelection? selection, {
    bool switchToMessagesTab = true,
  }) {
    state = state.copyWith(
      activeChat: selection,
      clearActiveChat: selection == null,
      activeWorkspaceTab:
          switchToMessagesTab ? 1 : state.activeWorkspaceTab,
    );
  }

  void resetForFirmSwitch() {
    state = const AdminWorkspaceNavState();
  }
}

final adminWorkspaceNavProvider =
    StateNotifierProvider<AdminWorkspaceNavNotifier, AdminWorkspaceNavState>(
        (ref) {
  final notifier = AdminWorkspaceNavNotifier();
  ref.listen<String?>(
    currentFirmProvider.select((f) => f?.firmId),
    (prev, next) {
      if (prev != null && next != null && prev != next) {
        notifier.resetForFirmSwitch();
      }
    },
  );
  return notifier;
});

/// Live unread count for the Admin "Team Chat" navigation entry.
///
/// Aggregates:
/// 1. Unread `@mentions` in `Firms/{firmId}/mentions/{uid}/items` (`read == false`)
/// 2. Unread 1:1 Direct Message conversations in `Users/{uid}/conversations` (`unseenCount > 0`,
///    excluding conversations explicitly stamped with a different `firmId`)
///
/// Never queries or reads department channels or non-member messages.
final adminChatUnreadCountProvider = StreamProvider<int>((ref) {
  final firmId = ref.watch(currentFirmProvider.select((f) => f?.firmId)) ?? '';
  final uid = ref.watch(
    firebaseUserProvider.select((a) {
      final fromStream = a.valueOrNull?.uid;
      if (fromStream != null && fromStream.isNotEmpty) return fromStream;
      try {
        return FirebaseAuth.instance.currentUser?.uid ?? '';
      } catch (_) {
        return '';
      }
    }),
  );

  if (firmId.isEmpty || uid.isEmpty) {
    return Stream<int>.value(0);
  }

  final controller = StreamController<int>();
  int unreadMentions = 0;
  int unreadDirectMessages = 0;

  void emitTotal() {
    if (!controller.isClosed) {
      controller.add(unreadMentions + unreadDirectMessages);
    }
  }

  final mentionsSub = DBService.instance
      .streamUnreadMentions(firmId: firmId, uid: uid, limit: 50)
      .listen(
    (snap) {
      unreadMentions = snap.docs.length;
      emitTotal();
    },
    onError: (_) {
      unreadMentions = 0;
      emitTotal();
    },
  );

  final dmSub = DBService.instance.streamConversations(uid).listen(
    (QuerySnapshot snap) {
      int sum = 0;
      for (final doc in snap.docs) {
        final data = doc.data();
        if (data is Map<String, dynamic>) {
          final convFirmId = data['firmId'] as String?;
          if (convFirmId != null &&
              convFirmId.isNotEmpty &&
              convFirmId != firmId) {
            continue;
          }
          final unseen = (data['unseenCount'] as num?)?.toInt() ?? 0;
          if (unseen > 0) {
            sum += unseen;
          }
        }
      }
      unreadDirectMessages = sum;
      emitTotal();
    },
    onError: (_) {
      unreadDirectMessages = 0;
      emitTotal();
    },
  );

  ref.onDispose(() {
    mentionsSub.cancel();
    dmSub.cancel();
    controller.close();
  });

  return controller.stream;
});
