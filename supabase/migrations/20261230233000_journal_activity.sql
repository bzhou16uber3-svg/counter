begin;

-- Existing rows keep their original entry date as the activity fallback.
alter table journal_storage.entries add column if not exists added_at timestamptz;
alter table journal_storage.entries alter column added_at set default now();

create or replace function public.shared_journal_activity(link_token text, request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  -- Validate the shared link without requesting any journal entries.
  begin
    perform public.shared_journal(link_token, '{"action":"read"}'::jsonb);
    raise exception 'Journal authorization check did not reject the invalid request';
  exception when invalid_parameter_value then
    null;
  end;

  return (
    select coalesce(jsonb_agg(to_jsonb(recent) order by occurred_at desc, event_id desc), '[]'::jsonb)
    from (
      select *
      from (
        select e.id as event_id, e.id as entry_id, 'entry'::text as kind,
               e.person, e.person as author, coalesce(e.added_at, e.entry_at) as occurred_at,
               e.ghost, e.rating,
               case when char_length(e.note) > 140 then left(e.note, 140) || '…' else e.note end as preview
        from journal_storage.entries e
        union all
        select f.id, e.id, 'comment', e.person, f.author, f.created_at,
               null::boolean, null::numeric,
               case when char_length(f.value) > 140 then left(f.value, 140) || '…' else f.value end
        from journal_storage.feedback f
        join journal_storage.entries e on e.id = f.entry_id
        where f.kind = 'comment'
      ) events
      order by occurred_at desc, event_id desc
      limit 20
    ) recent
  );
end;
$$;

revoke all on function public.shared_journal_activity(text, jsonb) from public, anon, authenticated;
grant execute on function public.shared_journal_activity(text, jsonb) to anon;
commit;
