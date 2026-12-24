import 'models.dart';

/// Only system administrators may attach or replace public event thumbnails.
bool canManageBloodDriveThumbnails(UserRole role) => role == UserRole.admin;
