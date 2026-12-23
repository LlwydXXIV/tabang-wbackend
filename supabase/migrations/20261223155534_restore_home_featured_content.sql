-- Restore the original featured Home card content in Supabase.
-- Keep the existing stable legacy_id so clients and references remain intact.
UPDATE public.content_items
SET
  title = 'One Donation, Three Lives',
  subtitle = 'A single donation can be separated into components that help different patients.',
  body = 'A whole-blood donation may be separated into red cells, platelets and plasma for different patients. Every donation must be screened and processed by qualified blood-service personnel before use.',
  tag = 'WHY DONATE',
  category = 'explore',
  image_path = 'assets/images/hero_donation.jpg',
  is_published = true,
  updated_at = now()
WHERE legacy_id = 'CNT-001';
