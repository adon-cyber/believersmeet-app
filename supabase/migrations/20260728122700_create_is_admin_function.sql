SET check_function_bodies = false;

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
AS 'SELECT EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND is_admin = TRUE)';
