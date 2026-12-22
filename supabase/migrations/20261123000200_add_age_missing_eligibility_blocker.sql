ALTER TYPE public.eligibility_blocker
  ADD VALUE IF NOT EXISTS 'age_missing' AFTER 'no_blood_type';
