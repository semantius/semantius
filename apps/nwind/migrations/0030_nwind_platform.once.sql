-- =====================================================
-- PLATFORM SAMPLE ROWS
-- =====================================================
-- Sample rows that show how platform features attach to a module. Runs once:
-- these tables are shared with every other module, so their rows are found by
-- name (module slug, queue name, process key, role slug, customer code)
-- rather than by an id, which would depend on what other modules inserted
-- first.

-- A general-purpose "events" queue for the entity change events of the
-- Northwind module.
INSERT INTO queues (queue_name) VALUES ('events');

-- Webhook receiver: inbound order intake, plus one successful log entry
INSERT INTO webhook_receivers (label, table_name, description, auth_type, secret, header_name, header_value)
VALUES ('Order Intake', 'orders', 'Inbound order webhook', 'hmac', 'nwind-demo-secret', '', '');

INSERT INTO webhook_receiver_logs (webhook_receiver_id, message_id, label, webhook_timestamp, received_timestamp, payload, result, error_message)
SELECT w.id, 'msg_ord-evt-0001', 'ord-evt-0001', '2026-01-01 12:34:00'::timestamptz, '2026-01-01 12:34:01'::timestamptz, '{"order_id": 10248}'::jsonb, '10', ''
FROM webhook_receivers w WHERE w.label = 'Order Intake';

-- Dashboard for the module landing page (visible to nwind:view holders)
INSERT INTO dashboards (label, config, position, module_id, view_permission)
VALUES ('Northwind Overview',
        '{"widgets": [{"type": "count", "entity": "orders"}]}'::jsonb,
        10,
        (SELECT id FROM modules WHERE module_slug = 'nwind'),
        'nwind:view');

-- RACI registry: the order fulfillment process with a transition gate on orders.status.
-- Registry only (no raci_assignments / validation_rules), so writes are not gated.
INSERT INTO processes (name, process_key, description, ordering, module_id)
VALUES ('Fulfill Order', 'fulfill_order', 'Ship a pending order', 10,
        (SELECT id FROM modules WHERE module_slug = 'nwind'));

INSERT INTO process_gates (process_id, entity, gate_kind, to_state, state_column, emits_events)
SELECT p.id, 'orders', 'transition', 'shipped', 'status', FALSE
FROM processes p WHERE p.process_key = 'fulfill_order';

-- Sample tasks: two on each of the first three and the last three customers,
-- open and waiting in the queue of the Northwind Sales role, with no assignee,
-- and fixed due dates. The tasks take their keys from the counter, as any
-- other task does, so they never collide with tasks created before this
-- module; inserted in the order listed, they are TASK-1 to TASK-12 on a fresh
-- install. Each has its customer, found by its customer code, as its parent
-- (attached_to), like any task created on a record: the database writes the
-- parent link (0450_attachables.sql), and the task goes with its customer, and
-- with this module's delete. A migration has no user, so created_by stays
-- empty.
INSERT INTO tasks (title, status, priority, due_at, assigned_role, attached_to)
SELECT s.title, '10', s.priority, s.due_at, r.id, 'customers:' || c.id
  FROM (VALUES
        (1, 'Collect overdue payment', '50', '2024-07-17 17:00:00+00'::timestamptz, 'ALFKI'),
        (2, 'Update the contact details', '30', '2024-07-23 17:00:00+00'::timestamptz, 'ALFKI'),
        (3, 'Send the new price list', '30', '2024-07-12 17:00:00+00'::timestamptz, 'ANATR'),
        (4, 'Collect overdue payment', '50', '2024-08-16 17:00:00+00'::timestamptz, 'ANATR'),
        (5, 'Send the new price list', '10', '2024-07-15 17:00:00+00'::timestamptz, 'ANTON'),
        (6, 'Review the credit limit', '10', '2024-08-05 17:00:00+00'::timestamptz, 'ANTON'),
        (7, 'Schedule a quarterly review', '50', '2026-05-08 17:00:00+00'::timestamptz, 'WHITC'),
        (8, 'Send the new price list', '30', '2026-05-20 17:00:00+00'::timestamptz, 'WHITC'),
        (9, 'Schedule a quarterly review', '30', '2026-05-08 17:00:00+00'::timestamptz, 'WILMK'),
        (10, 'Review the credit limit', '30', '2026-05-25 17:00:00+00'::timestamptz, 'WILMK'),
        (11, 'Make a welcome call', '50', '2026-05-10 17:00:00+00'::timestamptz, 'WOLZA'),
        (12, 'Schedule a quarterly review', '10', '2026-05-12 17:00:00+00'::timestamptz, 'WOLZA')
       ) AS s (n, title, priority, due_at, customer_code)
  JOIN roles r ON r.slug = 'northwind_sales'
  JOIN customers c ON c.customer_id = s.customer_code
 ORDER BY s.n;

-- Queue mapping: every new order enqueues an entity_event on the 'events' queue.
-- Created after the data load so the import itself does not enqueue 830 messages.
INSERT INTO queue_table_events (queue_id, event_name, table_name, event_handler)
SELECT q.id, 'Order created', 'orders', 'insert'
FROM queues q WHERE q.queue_name = 'events';
