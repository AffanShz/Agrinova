-- OWASP MASVS-AUTH-2 / MASVS-CODE-4 Hardening Reference Migration
-- Deploy to Supabase PostgreSQL to enforce server-side quota limits and safe search_path.

CREATE OR REPLACE FUNCTION public.increment_daily_chat_quota(p_daily_limit INT DEFAULT 5)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id UUID;
    v_is_premium BOOLEAN := false;
    v_current_count INT := 0;
    v_today DATE := CURRENT_DATE;
    v_limit CONSTANT INT := 5;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RETURN jsonb_build_object('allowed', false, 'reason', 'UNAUTHORIZED', 'remaining', 0);
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE user_id = v_user_id AND status = 'active' AND expires_at > NOW()
    ) INTO v_is_premium;

    IF v_is_premium THEN
        RETURN jsonb_build_object('allowed', true, 'reason', 'PREMIUM_USER', 'remaining', 999999);
    END IF;

    INSERT INTO public.user_chat_usage (user_id, usage_date, message_count, updated_at)
    VALUES (v_user_id, v_today, 1, NOW())
    ON CONFLICT (user_id, usage_date)
    DO UPDATE SET
        message_count = public.user_chat_usage.message_count + 1,
        updated_at = NOW()
    RETURNING message_count INTO v_current_count;

    IF v_current_count > v_limit THEN
        UPDATE public.user_chat_usage
        SET message_count = v_limit
        WHERE user_id = v_user_id AND usage_date = v_today;

        RETURN jsonb_build_object('allowed', false, 'reason', 'QUOTA_EXCEEDED', 'remaining', 0, 'count', v_limit);
    END IF;

    RETURN jsonb_build_object('allowed', true, 'reason', 'SUCCESS', 'remaining', (v_limit - v_current_count), 'count', v_current_count);
END;
$$;

CREATE OR REPLACE FUNCTION public.increment_daily_image_quota(p_daily_limit INT DEFAULT 3)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id UUID;
    v_is_premium BOOLEAN := false;
    v_current_count INT := 0;
    v_today DATE := CURRENT_DATE;
    v_limit CONSTANT INT := 3;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RETURN jsonb_build_object('allowed', false, 'reason', 'UNAUTHORIZED', 'remaining', 0);
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE user_id = v_user_id AND status = 'active' AND expires_at > NOW()
    ) INTO v_is_premium;

    IF v_is_premium THEN
        RETURN jsonb_build_object('allowed', true, 'reason', 'PREMIUM_USER', 'remaining', 999999);
    END IF;

    INSERT INTO public.user_chat_usage (user_id, usage_date, message_count, image_count, updated_at)
    VALUES (v_user_id, v_today, 0, 1, NOW())
    ON CONFLICT (user_id, usage_date)
    DO UPDATE SET
        image_count = public.user_chat_usage.image_count + 1,
        updated_at = NOW()
    RETURNING image_count INTO v_current_count;

    IF v_current_count > v_limit THEN
        UPDATE public.user_chat_usage
        SET image_count = v_limit
        WHERE user_id = v_user_id AND usage_date = v_today;

        RETURN jsonb_build_object('allowed', false, 'reason', 'QUOTA_EXCEEDED', 'remaining', 0, 'count', v_limit);
    END IF;

    RETURN jsonb_build_object('allowed', true, 'reason', 'SUCCESS', 'remaining', (v_limit - v_current_count), 'count', v_current_count);
END;
$$;

ALTER FUNCTION public.get_or_sync_user_subscription() SET search_path = public, pg_temp;
ALTER FUNCTION public.refund_daily_chat_quota() SET search_path = public, pg_temp;
ALTER FUNCTION public.refund_daily_image_quota() SET search_path = public, pg_temp;
ALTER FUNCTION public.is_admin() SET search_path = public, pg_temp;
ALTER FUNCTION public.admin_get_users_subscriptions() SET search_path = public, pg_temp;
ALTER FUNCTION public.admin_set_subscription(UUID, TEXT, INT, INT) SET search_path = public, pg_temp;
ALTER FUNCTION public.admin_cancel_subscription(UUID) SET search_path = public, pg_temp;
