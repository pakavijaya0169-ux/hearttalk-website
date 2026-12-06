CREATE OR REPLACE FUNCTION public.hearttalk_send_gift(target_host_id uuid, selected_gift_code text, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_sender uuid:=auth.uid();
 v_price integer;
 v_title text;
 v_emoji text;
 v_host_share integer;
 v_platform_share integer;
 v_host_share_paise bigint;
 v_platform_share_paise bigint;
 v_event uuid;
 v_balance bigint;
 v_result jsonb;
 v_sender_name text;
begin
 if v_sender is null then raise exception 'Authentication required'; end if;
 if not exists(
  select 1 from public.profiles p
  where p.id=v_sender and p.gender='male' and p.account_status='active'
 ) then raise exception 'Only active male Users can send gifts'; end if;
 if p_request_id is null then raise exception 'Gift request ID is required'; end if;
 if target_host_id is null or target_host_id=v_sender then raise exception 'Choose another member'; end if;

 perform 1 from auth.users where id in (v_sender,target_host_id) order by id for update;

 select result into v_result
 from public.hearttalk_gift_requests
 where sender_id=v_sender and request_id=p_request_id;
 if v_result is not null then return v_result; end if;

 if exists(
  select 1 from public.blocked_users b
  where (b.blocker_id=v_sender and b.blocked_user_id=target_host_id)
     or (b.blocker_id=target_host_id and b.blocked_user_id=v_sender)
 ) then
  raise exception 'You cannot send a gift because this conversation is blocked';
 end if;

 if not exists(
  select 1 from public.hosts h
  join public.host_applications a on a.user_id=h.user_id and a.status='approved'
  join public.profiles p on p.id=h.user_id
   and p.gender='female' and p.age>=18 and p.account_status='active'
  join public.profile_review_queue q on q.profile_id=h.user_id and q.status='approved'
  join public.host_kyc_documents d on d.user_id=h.user_id
   and d.document_type='video_selfie' and d.status='approved'
  where h.user_id=target_host_id and h.host_status='active'
 ) then
  raise exception 'Host is not approved';
 end if;

 select coin_price,title,emoji into v_price,v_title,v_emoji
 from public.hearttalk_gift_catalog
 where gift_code=selected_gift_code and active=true;

 if v_price is null or v_price<1 then raise exception 'Gift is unavailable'; end if;

 select coalesce(sum(amount),0) into v_balance
 from public.wallet_ledger where user_id=v_sender;
 if v_balance<v_price then raise exception 'Not enough coins'; end if;

 -- Host Reward Coin and HeartTalk share are each separate ₹0.50 accounting units.
 v_host_share:=v_price;
 v_platform_share:=v_price;
 v_host_share_paise:=v_price::bigint*50;
 v_platform_share_paise:=v_price::bigint*50;

 insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(v_sender,-v_price,'spend','gift:'||pg_catalog.gen_random_uuid()::text);

 insert into public.hearttalk_gift_events(
  sender_id,host_id,gift_code,coin_price,
  host_share_coins,platform_share_coins,host_share_paise,platform_share_paise
 )
 values(
  v_sender,target_host_id,selected_gift_code,v_price,
  v_host_share,v_platform_share,v_host_share_paise,v_platform_share_paise
 )
 returning id into v_event;

 insert into public.hearttalk_host_earnings(host_id,gift_event_id,earned_coins)
 values(target_host_id,v_event,v_host_share);

 insert into public.hearttalk_host_cash_ledger(
  host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
 )
 values(
  target_host_id,v_host_share_paise,'earning_credit',v_event,
  'gift:'||v_event::text,'Gift Host rewards at ₹0.50 per Host Reward Coin',null
 )
 on conflict(host_id,source_reference) do nothing;

 select coalesce(nullif(trim(p.display_name),''),nullif(trim(p.username),''),'A HeartTalk member')
 into v_sender_name from public.profiles p where p.id=v_sender;
 if v_sender_name is null then v_sender_name:='A HeartTalk member'; end if;

 insert into public.messages(sender_id,receiver_id,message)
 values(
  v_sender,target_host_id,
  '[[GIFT]]'||jsonb_build_object(
   'gift_event_id',v_event,'gift_code',selected_gift_code,
   'title',v_title,'emoji',v_emoji,'coin_price',v_price,
   'host_earned_coins',v_host_share,
   'host_earned_value_paise',v_host_share_paise,
   'platform_share_coins',v_platform_share,
   'platform_share_value_paise',v_platform_share_paise
  )::text
 );

 insert into public.notifications(user_id,kind,title,body,data)
 values(
  target_host_id,'gift_received','You received a gift!',
  v_sender_name||' sent you '||coalesce(v_emoji,'🎁')||' '||v_title||'.',
  jsonb_build_object(
   'gift_event_id',v_event,'sender_id',v_sender,'sender_name',v_sender_name,
   'gift_code',selected_gift_code,'gift_title',v_title,'gift_emoji',v_emoji,
   'coin_price',v_price,'host_earned_coins',v_host_share,
   'host_earned_value_paise',v_host_share_paise,
   'platform_share_coins',v_platform_share,
   'platform_share_value_paise',v_platform_share_paise,
   'conversation_user_id',v_sender
  )
 );

 v_result:=jsonb_build_object(
  'gift_event_id',v_event,'gift_code',selected_gift_code,
  'gift_title',v_title,'gift_emoji',v_emoji,'coin_price',v_price,
  'host_earned_coins',v_host_share,'host_earned_value_paise',v_host_share_paise,
  'platform_share_coins',v_platform_share,
  'platform_share_value_paise',v_platform_share_paise,
  'status','delivered'
 );

 insert into public.hearttalk_gift_requests(sender_id,request_id,result)
 values(v_sender,p_request_id,v_result);

 return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.hearttalk_send_live_room_gift(p_room_id uuid, p_gift_code text, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_sender uuid:=auth.uid();
 v_host uuid;
 v_price integer;
 v_title text;
 v_emoji text;
 v_balance bigint;
 v_event uuid;
 v_live_event uuid;
 v_sender_name text;
 v_result jsonb;
 v_host_share integer;
 v_cash_paise bigint;
begin
 if v_sender is null then raise exception 'Authentication required'; end if;
 if not exists(
  select 1 from public.profiles p
  where p.id=v_sender and p.gender='male' and p.account_status='active'
 ) then raise exception 'Only active male Users can send gifts'; end if;
 if p_room_id is null or p_gift_code is null or p_request_id is null then
  raise exception 'Live room, gift and request ID are required';
 end if;

 perform 1 from auth.users where id=v_sender for update;

 select result into v_result
 from public.hearttalk_gift_requests
 where sender_id=v_sender and request_id=p_request_id;
 if v_result is not null then return v_result; end if;

 select r.host_id into v_host
 from public.live_rooms r
 where r.id=p_room_id and r.status='live'
 for update;
 if v_host is null then raise exception 'This live room is no longer active'; end if;
 if v_host=v_sender then raise exception 'Hosts cannot send gifts to themselves'; end if;

 if not exists(
  select 1 from public.live_room_members m
  where m.room_id=p_room_id and m.user_id=v_sender and m.left_at is null
 ) then raise exception 'Join the live room before sending a gift'; end if;

 if not exists(
  select 1 from public.hosts h
  join public.host_applications a on a.user_id=h.user_id and a.status='approved'
  join public.profiles p on p.id=h.user_id
   and p.gender='female' and p.age>=18 and p.account_status='active'
  join public.profile_review_queue q on q.profile_id=h.user_id and q.status='approved'
  join public.host_kyc_documents d on d.user_id=h.user_id
   and d.status='approved' and d.document_type in ('selfie','video_selfie')
  where h.user_id=v_host and h.host_status='active'
 ) then raise exception 'Live Host verification is not active'; end if;

 if exists(
  select 1 from public.blocked_users b
  where (b.blocker_id=v_sender and b.blocked_user_id=v_host)
     or (b.blocker_id=v_host and b.blocked_user_id=v_sender)
 ) then raise exception 'You cannot gift this Host because the member relationship is blocked'; end if;

 select c.coin_price,c.title,c.emoji
 into v_price,v_title,v_emoji
 from public.hearttalk_gift_catalog c
 where c.gift_code=p_gift_code and c.active=true;
 if v_price is null or v_price<1 then raise exception 'Gift is unavailable'; end if;

 select coalesce(sum(amount),0) into v_balance
 from public.wallet_ledger where user_id=v_sender;
 if v_balance<v_price then raise exception 'Not enough coins'; end if;

 v_host_share:=v_price;
 v_cash_paise:=v_price::bigint*50;

 insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(v_sender,-v_price,'spend','live_gift:'||p_room_id::text||':'||p_request_id::text);

 insert into public.hearttalk_gift_events(
  sender_id,host_id,gift_code,coin_price,
  host_share_coins,platform_share_coins,host_share_paise,platform_share_paise
 )
 values(
  v_sender,v_host,p_gift_code,v_price,
  v_price,v_price,v_cash_paise,v_cash_paise
 )
 returning id into v_event;

 insert into public.hearttalk_host_earnings(host_id,gift_event_id,earned_coins)
 values(v_host,v_event,v_host_share);

 insert into public.hearttalk_host_cash_ledger(
  host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
 )
 values(
  v_host,v_cash_paise,'earning_credit',v_event,'gift:'||v_event::text,
  'Live gift Host rewards at ₹0.50 per Host Reward Coin',null
 )
 on conflict(host_id,source_reference) do nothing;

 select coalesce(nullif(trim(p.display_name),''),nullif(trim(p.username),''),'A HeartTalk member')
 into v_sender_name
 from public.profiles p where p.id=v_sender;
 if v_sender_name is null then v_sender_name:='A HeartTalk member'; end if;

 insert into public.hearttalk_live_room_gift_events(
  room_id,gift_event_id,request_id,sender_id,host_id,sender_name,
  gift_code,gift_title,emoji,coin_price,host_earned_coins,
  host_earned_value_paise,platform_share_value_paise
 )
 values(
  p_room_id,v_event,p_request_id,v_sender,v_host,v_sender_name,
  p_gift_code,v_title,v_emoji,v_price,v_host_share,
  v_cash_paise,v_cash_paise
 )
 returning id into v_live_event;

 insert into public.notifications(user_id,kind,title,body,data)
 values(
  v_host,'gift_received','You received a live gift!',
  v_sender_name||' sent you '||coalesce(v_emoji,'🎁')||' '||v_title||' in your live room.',
  jsonb_build_object(
   'gift_event_id',v_event,'live_gift_event_id',v_live_event,
   'room_id',p_room_id,'sender_id',v_sender,'sender_name',v_sender_name,
   'gift_code',p_gift_code,'gift_title',v_title,'gift_emoji',v_emoji,
   'coin_price',v_price,'host_earned_coins',v_host_share,
   'host_earned_value_paise',v_cash_paise,
   'platform_share_value_paise',v_cash_paise
  )
 );

 v_result:=jsonb_build_object(
  'request_id',p_request_id,'gift_event_id',v_event,
  'emoji',v_emoji,'gift_title',v_title,
  'coin_price',v_price,
  'host_earned_coins',v_host_share,
  'host_earned_value_paise',v_cash_paise,
  'platform_share_value_paise',v_cash_paise,
  'status','delivered'
 );

 insert into public.hearttalk_gift_requests(sender_id,request_id,result)
 values(v_sender,p_request_id,v_result);

 return v_result;
end;
$function$;
