CREATE TABLE IF NOT EXISTS public.app_data (
    id         serial PRIMARY KEY,
    payload    text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.app_data (payload)
SELECT v.payload
FROM (VALUES ('alpha'), ('beta'), ('gamma')) AS v(payload)
WHERE NOT EXISTS (SELECT 1 FROM public.app_data);
