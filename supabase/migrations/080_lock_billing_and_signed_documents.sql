-- 080: Lukk hull funnet 2026-12-27 i livsløpstest med virtuelle firmaer.
--
-- RLS slapper organisasjonsadmin og medlemmer til å oppdatere HELE raden.
-- Dermed kunne en innlogget bruker via API-et:
--   * gi egen bedrift aktivt abonnement / ISO-modul / evig prøveperiode
--   * endre innholdet i signerte dokumenter, eller gjøre dem til utkast
--   * gi seg selv qualified_signer og is_echoo_staff
--
-- Triggerne er SECURITY INVOKER: current_user er 'authenticated'/'anon' kun
-- for direkte API-kall. service_role (webhook, signup) og SECURITY DEFINER-
-- funksjoner (signup_organization, recalc_org_storage) går uhindret.

create or replace function public.protect_org_billing()
returns trigger language plpgsql set search_path = public as $$
begin
  if current_user not in ('authenticated', 'anon') or public.is_echoo_staff() then
    return new;
  end if;
  if (to_jsonb(new) -> 'subscription_status', to_jsonb(new) -> 'plan_tier',
      to_jsonb(new) -> 'plan', to_jsonb(new) -> 'has_iso_addon',
      to_jsonb(new) -> 'trial_ends_at', to_jsonb(new) -> 'locked_at',
      to_jsonb(new) -> 'stripe_customer_id', to_jsonb(new) -> 'stripe_subscription_id',
      to_jsonb(new) -> 'storage_used_bytes')
     is distinct from
     (to_jsonb(old) -> 'subscription_status', to_jsonb(old) -> 'plan_tier',
      to_jsonb(old) -> 'plan', to_jsonb(old) -> 'has_iso_addon',
      to_jsonb(old) -> 'trial_ends_at', to_jsonb(old) -> 'locked_at',
      to_jsonb(old) -> 'stripe_customer_id', to_jsonb(old) -> 'stripe_subscription_id',
      to_jsonb(old) -> 'storage_used_bytes') then
    raise exception 'Ikke tillatt: abonnementsfelt kan kun endres av Echoo';
  end if;
  return new;
end $$;

drop trigger if exists trg_protect_org_billing on public.organizations;
create trigger trg_protect_org_billing
  before update on public.organizations
  for each row execute function public.protect_org_billing();

create or replace function public.protect_profile_flags()
returns trigger language plpgsql set search_path = public as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  if new.is_echoo_staff is distinct from old.is_echoo_staff
     and not public.is_echoo_staff() then
    raise exception 'Ikke tillatt: Echoo-tilgang kan kun gis av Echoo';
  end if;
  if new.qualified_signer is distinct from old.qualified_signer
     and not public.is_admin() then
    raise exception 'Ikke tillatt: signeringsrett kan kun endres av administrator';
  end if;
  return new;
end $$;

drop trigger if exists trg_protect_profile_flags on public.profiles;
create trigger trg_protect_profile_flags
  before update on public.profiles
  for each row execute function public.protect_profile_flags();

create or replace function public.protect_signed_documents()
returns trigger language plpgsql set search_path = public as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if tg_op = 'INSERT' then
    if new.status::text <> 'utkast' then
      raise exception 'Ikke tillatt: nye dokumenter må starte som utkast';
    end if;
    return new;
  end if;

  if old.status::text <> 'utkast' then
    -- Godkjenningsflyten (status, approved_*, rejected_*) er fortsatt lov.
    if new.status::text = 'utkast'
       or (new.data, new.kind, new.version, new.project_id, new.organization_id,
           new.created_by, new.signed_by, new.signed_at, new.signature_snapshot,
           new.pdf_path)
          is distinct from
          (old.data, old.kind, old.version, old.project_id, old.organization_id,
           old.created_by, old.signed_by, old.signed_at, old.signature_snapshot,
           old.pdf_path) then
      raise exception 'Ikke tillatt: signerte dokumenter er låst. Lag en ny versjon.';
    end if;
    return new;
  end if;

  if new.status::text <> 'utkast' then
    if new.status::text <> 'signert' or new.signed_by is distinct from auth.uid() then
      raise exception 'Ikke tillatt: et utkast kan kun signeres av innlogget bruker';
    end if;
    if new.kind::text = 'samsvarserklaering' and not exists (
      select 1 from public.profiles p
      where p.id = auth.uid()
        and (p.role::text in ('installator', 'bemyndiget') or p.qualified_signer)
    ) then
      raise exception 'Ikke tillatt: samsvarserklæring krever installatør eller bemyndiget';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_protect_signed_documents on public.documents;
create trigger trg_protect_signed_documents
  before insert or update on public.documents
  for each row execute function public.protect_signed_documents();

-- Tilbakerulling:
--   drop trigger trg_protect_org_billing on public.organizations;
--   drop trigger trg_protect_profile_flags on public.profiles;
--   drop trigger trg_protect_signed_documents on public.documents;
