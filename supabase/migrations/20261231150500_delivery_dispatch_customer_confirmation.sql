alter table public.orders
  add column if not exists shipped_at timestamptz,
  add column if not exists customer_received_at timestamptz;

create or replace function public.submit_public_cafe_request(p_payload jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $function$
declare
  v_payload jsonb := p_payload;
  v_slot timestamptz;
begin
  if jsonb_typeof(p_payload)<>'object' then raise exception 'INVALID_PAYLOAD'; end if;
  if coalesce(p_payload->>'request_key','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
    then raise exception 'REQUEST_KEY_REQUIRED'; end if;
  if p_payload ? 'order' and p_payload->'order'<>'null'::jsonb then
    if coalesce(p_payload#>>'{order,order_type}','') not in ('delivery','pickup','table_preorder')
      then raise exception 'INVALID_ORDER_TYPE'; end if;
    if coalesce(jsonb_typeof(p_payload->'items'),'')<>'array'
      or coalesce(jsonb_array_length(p_payload->'items'),0)<1
      or jsonb_array_length(p_payload->'items')>30 then raise exception 'INVALID_ORDER_ITEMS'; end if;
    if p_payload#>>'{order,order_type}'='delivery' then
      v_slot := now()+interval '1 hour';
      v_payload := jsonb_set(
        jsonb_set(v_payload,'{order,requested_date}',to_jsonb((v_slot at time zone 'Asia/Tehran')::date::text),true),
        '{order,requested_time}',to_jsonb(to_char(v_slot at time zone 'Asia/Tehran','HH24:MI')),true
      );
    end if;
  end if;
  if p_payload ? 'reservation' and p_payload->'reservation'<>'null'::jsonb then
    if coalesce(p_payload#>>'{reservation,party_size}','') !~ '^\d+$'
      or (coalesce(p_payload#>>'{reservation,table_id}','')<>'' and coalesce(p_payload#>>'{reservation,table_id}','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
      or coalesce(p_payload#>>'{reservation,requested_area}','') not in ('outdoor_grill','outdoor_regular','indoor','vip')
      then raise exception 'INVALID_RESERVATION_FIELDS'; end if;
  end if;
  if not (p_payload ? 'order') and not (p_payload ? 'reservation') then raise exception 'EMPTY_REQUEST'; end if;
  return private.submit_public_cafe_request(v_payload);
end;
$function$;

create or replace function public.manager_review_payment(p_payment_id uuid, p_decision text, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_payment public.payments%rowtype;
  v_new_status text;
begin
  if not public.is_cafe_staff() then raise exception 'NOT_AUTHORIZED'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'INVALID_PAYMENT_DECISION'; end if;
  select * into v_payment from public.payments where id=p_payment_id for update;
  if not found or v_payment.status<>'submitted' then raise exception 'PAYMENT_NOT_SUBMITTED'; end if;
  v_new_status:=p_decision;
  update public.payments
  set status=v_new_status,reviewed_by=auth.uid(),reviewed_at=now(),
      note=left(nullif(btrim(p_note),''),1000),
      receipt_deadline_at=case when p_decision='rejected' then now()+interval '10 minutes' else null end
  where id=p_payment_id;
  if v_payment.order_id is not null then
    update public.orders o
    set status=case
          when p_decision='approved' and o.order_type='delivery' then 'preparing'
          when p_decision='approved' then 'accepted'
          else 'awaiting_payment'
        end,
        table_session_id=case
          when p_decision='approved' and o.table_session_id is null then (
            select s.id from public.table_sessions s
            where s.reservation_id=o.reservation_id and s.status in ('open','extension_requested')
            order by s.opened_at desc limit 1
          )
          else o.table_session_id
        end,
        updated_at=now()
    where o.id=v_payment.order_id;
    if p_decision='approved' then
      update public.table_sessions s
      set prepaid_total_toman=coalesce(s.prepaid_total_toman,0)+v_payment.amount_toman,updated_at=now()
      from public.orders o
      where o.id=v_payment.order_id and o.table_session_id=s.id
        and s.status in ('open','extension_requested');
    end if;
  end if;
  if v_payment.reservation_id is not null then
    update public.reservations
    set status=case when p_decision='approved' then 'approved' else 'awaiting_payment' end,updated_at=now()
    where id=v_payment.reservation_id;
  end if;
  return jsonb_build_object('ok',true,'payment_id',p_payment_id,'status',v_new_status);
end;
$function$;

create or replace function public.confirm_public_delivery_received(p_request_key uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_order public.orders%rowtype;
begin
  select * into v_order
  from public.orders
  where request_key=p_request_key and order_type='delivery'
  for update;
  if not found then raise exception 'DELIVERY_ORDER_NOT_FOUND'; end if;
  if v_order.status='completed' and v_order.customer_received_at is not null then
    return jsonb_build_object('ok',true,'duplicate',true,'order_id',v_order.id,'status','completed');
  end if;
  if v_order.status<>'shipped' or v_order.shipped_at is null then
    raise exception 'DELIVERY_NOT_MARKED_SHIPPED';
  end if;
  update public.orders
  set status='completed',delivered_at=now(),customer_received_at=now(),updated_at=now()
  where id=v_order.id;
  return jsonb_build_object('ok',true,'duplicate',false,'order_id',v_order.id,'status','completed','customer_received_at',now());
end;
$function$;

revoke all on function public.confirm_public_delivery_received(uuid) from public, anon, authenticated;
grant execute on function public.confirm_public_delivery_received(uuid) to service_role;
