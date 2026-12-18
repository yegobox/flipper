import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:supabase_models/brick/models/conversation.model.dart';
import 'package:supabase_models/brick/models/message.model.dart';
import '../theme/ai_theme.dart';
import 'package:intl/intl.dart';

/// Widget that displays a list of AI conversations with a modern, clean design.
class ConversationList extends StatelessWidget {
  final List<Conversation> conversations;
  final String currentConversationId;
  final Function(String) onConversationSelected;
  final Function(String) onDeleteConversation;
  final VoidCallback onNewConversation;

  /// Opens WhatsApp setup through the screen that owns the connection state,
  /// so it refreshes after a change. Null hides the item (Personal or Local
  /// mode).
  final VoidCallback? onConnectWhatsApp;

  const ConversationList({
    super.key,
    required this.conversations,
    required this.currentConversationId,
    required this.onConversationSelected,
    required this.onDeleteConversation,
    required this.onNewConversation,
    this.onConnectWhatsApp,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 300,
      color: AiTheme.surfaceColor,
      child: Column(
        children: [
          _buildHeader(context),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              itemCount: conversations.length,
              itemBuilder: (context, index) {
                final conversation = conversations[index];
                final messages = conversation.messages ?? [];
                final lastMessage = messages.isNotEmpty ? messages.first : null;

                return _buildConversationTile(
                  context: context,
                  conversation: conversation,
                  lastMessage: lastMessage,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 12), // Reduced padding
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AiTheme.borderColor, width: 1),
        ),
      ),
      child: Row(
        children: [
          Text(
            context.flipperL10n.aiConversations,
            style: const TextStyle(
              fontSize: 16, // Slightly smaller font
              fontWeight: FontWeight.w600,
              color: AiTheme.textColor,
            ),
          ),
          const Spacer(),
          // Single add button with dropdown menu
          PopupMenuButton<String>(
            icon: const Icon(Icons.add_rounded, color: AiTheme.primaryColor),
            tooltip: context.flipperL10n.aiAdd,
            splashRadius: 16,
            padding: EdgeInsets.zero,
            offset: const Offset(0, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'new_conversation',
                child: Row(
                  children: [
                    const Icon(
                      Icons.chat_bubble_outline_rounded,
                      color: AiTheme.primaryColor,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Text(context.flipperL10n.aiNewConversation),
                  ],
                ),
              ),
              if (onConnectWhatsApp != null)
                PopupMenuItem(
                  value: 'connect_whatsapp',
                  child: Row(
                    children: [
                      const Icon(
                        Icons.chat_rounded,
                        color: AiTheme.whatsAppGreen,
                        size: 20,
                      ),
                      const SizedBox(width: 12),
                      Text(context.flipperL10n.aiWhatsappConnect),
                    ],
                  ),
                ),
            ],
            onSelected: (value) {
              if (value == 'new_conversation') {
                onNewConversation();
              } else if (value == 'connect_whatsapp') {
                onConnectWhatsApp?.call();
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildConversationTile({
    required BuildContext context,
    required Conversation conversation,
    Message? lastMessage,
  }) {
    final conversationId = conversation.id;
    final isSelected = conversationId == currentConversationId;

    // Priority:
    // 1. The renamed conversation title
    // 2. The first message text
    // 3. Fallback to "New Conversation"
    final title = (conversation.title.isNotEmpty &&
            conversation.title != "New Conversation")
        ? conversation.title
        : (lastMessage?.text.split('\n').first ??
            // 'New Conversation' is the stored default title; show it localized.
            (conversation.title == 'New Conversation'
                ? context.flipperL10n.aiNewConversation
                : conversation.title));

    final timestamp =
        lastMessage?.timestamp ?? conversation.createdAt ?? DateTime.now();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onConversationSelected(conversationId),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 2), // Reduced margin
          padding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 8,
          ), // Reduced padding
          decoration: BoxDecoration(
            color: isSelected
                ? AiTheme.primaryColor.withValues(alpha: 0.1)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(
                Icons.chat_bubble_outline_rounded,
                color:
                    isSelected ? AiTheme.primaryColor : AiTheme.secondaryColor,
                size: 18, // Slightly smaller icon
              ),
              const SizedBox(width: 8), // Reduced spacing
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13, // Slightly smaller font
                        fontWeight:
                            isSelected ? FontWeight.w600 : FontWeight.w500,
                        color: AiTheme.textColor,
                      ),
                    ),
                    const SizedBox(height: 2), // Reduced spacing
                    Text(
                      _formatTimestamp(timestamp),
                      style: TextStyle(
                        fontSize: 11, // Slightly smaller font
                        color: AiTheme.hintColor,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                ),
                style: ButtonStyle(
                  foregroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.hovered)) {
                      return Colors.red;
                    }
                    return AiTheme.secondaryColor;
                  }),
                  overlayColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.hovered)) {
                      return Colors.red.withValues(alpha: 0.1);
                    }
                    return null;
                  }),
                ),
                onPressed: () => onDeleteConversation(conversationId),
                tooltip: context.flipperL10n.aiDeleteConversation,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatTimestamp(DateTime timestamp) {
    // Normalise to local time so UTC-stored values compare correctly
    final localTimestamp = timestamp.isUtc ? timestamp.toLocal() : timestamp;
    final now = DateTime.now();
    final difference = now.difference(localTimestamp);

    if (difference.inDays > 7) {
      return DateFormat('MMM d').format(localTimestamp);
    } else if (difference.inDays > 0) {
      return FlipperL10n.current.aiDaysAgo('${difference.inDays}');
    } else if (difference.inHours > 0) {
      return FlipperL10n.current.aiDataSourceHoursAgo('${difference.inHours}');
    } else if (difference.inMinutes > 0) {
      return FlipperL10n.current
          .aiDataSourceMinutesAgo('${difference.inMinutes}');
    } else {
      return FlipperL10n.current.aiDataSourceJustNow;
    }
  }
}
