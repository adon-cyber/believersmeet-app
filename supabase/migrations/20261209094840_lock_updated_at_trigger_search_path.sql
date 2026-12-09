-- Pin the timestamp trigger to an empty search_path.
-- The function only updates NEW.updated_at and needs no unqualified object lookup.
ALTER FUNCTION public.update_updated_at_column() SET search_path = '';
