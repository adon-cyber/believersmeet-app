ALTER POLICY volunteer_signups_own_select
ON public.volunteer_signups
USING (user_id = (SELECT auth.uid()));
