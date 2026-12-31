alter table public.orders drop constraint if exists orders_status_check;

alter table public.orders
  add constraint orders_status_check
  check (
    status = any (
      array[
        'pending'::text,
        'awaiting_payment'::text,
        'payment_submitted'::text,
        'accepted'::text,
        'preparing'::text,
        'ready'::text,
        'shipped'::text,
        'completed'::text,
        'rejected'::text
      ]
    )
  );
