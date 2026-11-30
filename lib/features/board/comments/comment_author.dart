/// Safe comment-author naming (P43).
///
/// Comments carry only `user_id`, so a name can appear on screen only when the
/// caller injects the public identity for that uid. This file reuses the
/// Journey Board's one safe rule — [PublicProfile.label] (`display name`, else
/// `@username`, else `Traveller`) — so a comment reply can never print a raw
/// uuid or a different spelling of the same person than the post card does.
///
/// Nothing here fetches: an unknown uid (or a null resolver) degrades to
/// `Traveller` rather than inventing a name.
library;

import '../profile/public_profile.dart';

/// Resolves the public identity of a comment author by uid.
///
/// Production wiring looks the uid up in the loaded
/// `public.public_profile_cards` rows; tests inject a map. Returning null
/// (unknown uid, profile not loaded) renders 'Traveller'.
typedef CommentAuthorProfiles = PublicProfile? Function(String userId);

/// Fallback label for an author with no public identity.
const String travellerLabel = 'Traveller';

/// Safe name for a comment author: [PublicProfile.label], else 'Traveller'.
///
/// Never returns the uid, an email, a phone number or a handle-less id.
String commentAuthorName(PublicProfile? profile) =>
    profile?.label ?? travellerLabel;
