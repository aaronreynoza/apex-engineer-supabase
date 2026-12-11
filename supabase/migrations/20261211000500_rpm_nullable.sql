-- DATAMODEL v1.3: AIM RPM channel is unusable, so samples.rpm is nullable.
alter table public.samples alter column rpm drop not null;
