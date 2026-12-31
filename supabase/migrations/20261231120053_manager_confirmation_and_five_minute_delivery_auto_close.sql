alter table public.orders
  add column if not exists delivery_manager_confirmed_at timestamptz,
  add column if not exists delivery_manager_confirmed_by uuid references auth.users(id),
  add column if not exists delivery_auto_closed_at timestamptz;

create or replace function public.confirm_public_delivery_received(p_request_key uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare v_order public.orders%rowtype;
begin
  select * into v_order from public.orders
  where request_key=p_request_key and order_type='delivery' for update;
  if not found then raise exception 'DELIVERY_ORDER_NOT_FOUND'; end if;
  if v_order.status='completed' and v_order.customer_received_at is not null then
    return jsonb_build_object('ok',true,'duplicate',true,'order_id',v_order.id,'status','completed','customer_received_at',v_order.customer_received_at);
  end if;
  if v_order.status<>'shipped' or v_order.shipped_at is null then raise exception 'DELIVERY_NOT_MARKED_SHIPPED'; end if;
  if v_order.customer_received_at is not null then
    return jsonb_build_object('ok',true,'duplicate',true,'order_id',v_order.id,'status','shipped','manager_confirmation_pending',true,'customer_received_at',v_order.customer_received_at,'auto_close_due_at',v_order.customer_received_at + interval '5 minutes');
  end if;
  update public.orders set customer_received_at=now(),updated_at=now() where id=v_order.id;
  return jsonb_build_object('ok',true,'duplicate',false,'order_id',v_order.id,'status','shipped','manager_confirmation_pending',true,'customer_received_at',now(),'auto_close_due_at',now() + interval '5 minutes');
end;
$function$;

create or replace function public.manager_close_customer_confirmed_delivery(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare v_order public.orders%rowtype;
begin
  if not public.is_cafe_staff() then raise exception 'NOT_AUTHORIZED'; end if;
  select * into v_order from public.orders where id=p_order_id and order_type='delivery' for update;
  if not found then raise exception 'DELIVERY_ORDER_NOT_FOUND'; end if;
  if v_order.status='completed' and v_order.customer_received_at is not null then
    return jsonb_build_object('ok',true,'duplicate',true,'order_id',v_order.id,'status','completed');
  end if;
  if v_order.status<>'shipped' or v_order.customer_received_at is null then raise exception 'CUSTOMER_RECEIPT_NOT_CONFIRMED'; end if;
  update public.orders set status='completed',delivered_at=now(),delivery_manager_confirmed_at=now(),
    delivery_manager_confirmed_by=auth.uid(),delivery_auto_closed_at=null,updated_at=now()
  where id=v_order.id;
  return jsonb_build_object('ok',true,'duplicate',false,'order_id',v_order.id,'status','completed','delivery_manager_confirmed_at',now());
end;
$function$;

create or replace function private.auto_close_customer_confirmed_deliveries()
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare v_count integer;
begin
  update public.orders set status='completed',delivered_at=now(),delivery_auto_closed_at=now(),
    delivery_manager_confirmed_at=null,delivery_manager_confirmed_by=null,updated_at=now()
  where order_type='delivery' and status='shipped' and customer_received_at is not null
    and customer_received_at <= now() - interval '5 minutes';
  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;

revoke all on function public.confirm_public_delivery_received(uuid) from public, anon, authenticated;
grant execute on function public.confirm_public_delivery_received(uuid) to service_role;
revoke all on function public.manager_close_customer_confirmed_delivery(uuid) from public, anon;
grant execute on function public.manager_close_customer_confirmed_delivery(uuid) to authenticated;
revoke all on function private.auto_close_customer_confirmed_deliveries() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname='auto-close-customer-confirmed-deliveries';
select cron.schedule('auto-close-customer-confirmed-deliveries','* * * * *','select private.auto_close_customer_confirmed_deliveries();');
