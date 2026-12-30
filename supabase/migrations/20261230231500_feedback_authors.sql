begin;
alter table journal_storage.feedback add column if not exists author text;
update journal_storage.feedback f
set author = case e.person when 'BB' then 'LB' else 'BB' end
from journal_storage.entries e
where e.id = f.entry_id and f.author is null;
alter table journal_storage.feedback alter column author set not null;
alter table journal_storage.feedback add constraint feedback_author_check check (author in ('BB','LB'));
drop index if exists journal_storage.journal_one_reaction;
create unique index journal_reaction_by_author
on journal_storage.feedback(entry_id, author) where kind = 'reaction';

create or replace function public.shared_journal_feedback(link_token text, request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  journal_person text := request ->> 'person';
  target_id uuid := (request ->> 'id')::uuid;
  feedback_id uuid := (request ->> 'feedback_id')::uuid;
  action text := request ->> 'action';
  message text := btrim(request ->> 'value');
  actor text := coalesce(request ->> 'author', case journal_person when 'BB' then 'LB' when 'LB' then 'BB' end);
begin
  -- The existing RPC checks the link first, then rejects an unknown journal.
  -- This validates the token without loading entries or duplicating its hash.
  begin
    perform public.shared_journal(link_token, '{"action":"read"}'::jsonb);
    raise exception 'Journal authorization check did not reject the invalid request';
  exception when invalid_parameter_value then
    null;
  end;

  if journal_person is null or journal_person not in ('BB','LB') or actor is null or actor not in ('BB','LB') then
    raise invalid_parameter_value using message = 'Choose BB or LB';
  end if;

  if action = 'list' then
    return (
      select coalesce(jsonb_agg(to_jsonb(f) order by f.created_at, f.id), '[]'::jsonb)
      from journal_storage.feedback f join journal_storage.entries e on e.id = f.entry_id
      where e.person = journal_person
    );
  end if;

  perform 1 from journal_storage.entries where id = target_id and person = journal_person for update;
  if not found then raise no_data_found using message = 'Entry not found'; end if;

  if action = 'reaction' and message in ('❤️','👻','🎉') then
    delete from journal_storage.feedback
    where entry_id = target_id and kind = 'reaction' and author = actor and value = message;
    if not found then
      insert into journal_storage.feedback (entry_id, kind, value, author)
      values (target_id, 'reaction', message, actor)
      on conflict (entry_id, author) where kind = 'reaction' do update set value = excluded.value;
    end if;
  elsif action = 'comment' and char_length(message) between 1 and 2000 then
    insert into journal_storage.feedback (entry_id, kind, value, author)
    values (target_id, 'comment', message, actor);
  elsif action = 'edit_comment' and char_length(message) between 1 and 2000 then
    update journal_storage.feedback set value = message
    where id = feedback_id and entry_id = target_id and kind = 'comment' and author = actor;
    if not found then raise no_data_found using message = 'Comment not found for this author'; end if;
  elsif action = 'delete_comment' then
    delete from journal_storage.feedback
    where id = feedback_id and entry_id = target_id and kind = 'comment' and author = actor;
    if not found then raise no_data_found using message = 'Comment not found for this author'; end if;
  else
    raise invalid_parameter_value using message = 'Invalid feedback';
  end if;
  return 'null'::jsonb;
end;
$$;
commit;
