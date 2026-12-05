-- 5 dic 2026: chats de Instagram sin teléfono + "¿Cómo nos conoció?"
alter table public.chats add column if not exists instagram text;
alter table public.chats add column if not exists source text;
