drop trigger if exists donor_applications_notify_staff
  on public.donor_applications;
create trigger donor_applications_notify_staff
after insert or update of submitted_at on public.donor_applications
for each row execute function public.notify_donor_application_staff();
