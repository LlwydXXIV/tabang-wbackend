import 'models.dart';

/// Request ownership is an identity check against the authenticated Supabase
/// user id (the profile primary key), never a patient's alias or display name.
/// The in-memory demo uses its own stable user ids through the same check.
bool requestBelongsToUser(BloodRequest request, String? authenticatedUserId) {
  if (authenticatedUserId == null || authenticatedUserId.isEmpty) return false;
  return request.requesterId == authenticatedUserId;
}

/// Combines the private, requester-scoped rows with the sanitized community
/// projection. A private row wins when both snapshots contain the same id so
/// its real owner id and private details are preserved. Replacing snapshots
/// through this function also avoids duplicates on refresh.
List<BloodRequest> mergeRequestSnapshots({
  required Iterable<BloodRequest> ownRequests,
  required Iterable<BloodRequest> publicRequests,
}) {
  final byId = <String, BloodRequest>{};
  for (final request in [...ownRequests, ...publicRequests]) {
    byId.putIfAbsent(request.id, () => request);
  }
  return List<BloodRequest>.unmodifiable(byId.values);
}
