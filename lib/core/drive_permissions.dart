import 'models.dart';

/// Active staff and system administrators may attach or replace public event thumbnails.
bool canManageBloodDriveThumbnails(UserRole role) => role.isAdminSide;
