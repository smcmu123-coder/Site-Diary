-- An event-trigger helper, never meant to be called over the API. (Applied 15 Dec 2026, audit.)
revoke execute on function public.rls_auto_enable() from anon, authenticated, public;
