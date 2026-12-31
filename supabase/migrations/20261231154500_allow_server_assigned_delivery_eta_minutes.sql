-- Delivery orders receive a server-assigned ETA exactly one hour after submission.
-- That ETA can fall at any minute; the 00/30-minute slot rule applies only to
-- customer-selected reservation/preorder times, not delivery ETAs.
do $fix$
declare
  v_def text;
  v_old text := 'or (v_order_type<>''pickup'' and extract(minute from v_time)::integer not in (0,30)) then raise exception ''ORDER_SLOT_INVALID''; end if;';
  v_new text := 'or (v_order_type not in (''pickup'',''delivery'') and extract(minute from v_time)::integer not in (0,30)) then raise exception ''ORDER_SLOT_INVALID''; end if;';
begin
  select pg_get_functiondef('private.submit_public_cafe_request(jsonb)'::regprocedure) into v_def;
  if length(v_def)-length(replace(v_def,v_old,'')) <> length(v_old) then
    raise exception 'Expected exact validation clause not found exactly once; refusing to alter function';
  end if;
  execute replace(v_def,v_old,v_new);
end;
$fix$;
