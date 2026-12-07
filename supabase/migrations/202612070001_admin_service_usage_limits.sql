
CREATE TABLE IF NOT EXISTS public.hearttalk_service_limit_settings (
  service_key text PRIMARY KEY,
  display_name text NOT NULL,
  provider text NOT NULL,
  plan_name text,
  limit_value numeric,
  unit text NOT NULL,
  period text NOT NULL DEFAULT 'monthly',
  warning_percent numeric NOT NULL DEFAULT 80,
  limit_source text NOT NULL DEFAULT 'Not configured',
  plan_verified boolean NOT NULL DEFAULT false,
  dashboard_url text,
  notes text,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hearttalk_service_limit_nonnegative CHECK (limit_value IS NULL OR limit_value >= 0),
  CONSTRAINT hearttalk_service_limit_warning CHECK (warning_percent >= 50 AND warning_percent <= 99)
);

ALTER TABLE public.hearttalk_service_limit_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.hearttalk_service_limit_settings FROM PUBLIC, anon, authenticated;

INSERT INTO public.hearttalk_service_limit_settings
(service_key,display_name,provider,plan_name,limit_value,unit,period,warning_percent,limit_source,plan_verified,dashboard_url,notes)
VALUES
('supabase_database','Database size','Supabase','Free (reference — verify actual organization plan)',500,'MB','per_project',80,'Published Supabase Free-plan allowance; actual project plan is not connected',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Database bytes are measured directly from PostgreSQL.'),
('supabase_storage','File Storage','Supabase','Free (reference — verify actual organization plan)',1,'GB','organization_monthly',80,'Published Supabase Free-plan allowance; actual organization plan is not connected',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Stored object sizes are measured from Storage metadata.'),
('supabase_egress','Egress / bandwidth','Supabase','Free (reference — verify actual organization plan)',5,'GB','organization_monthly',80,'Published Supabase Free-plan uncached egress reference; usage is not measured by this SQL monitor',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Check the Supabase Usage dashboard for uncached and cached egress separately.'),
('supabase_mau','Monthly active users','Supabase','Free (reference — verify actual organization plan)',50000,'users','organization_monthly',80,'Published Supabase Free-plan allowance; dashboard does not currently fetch billed MAU',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Presence users are shown as an app activity proxy, not billed MAU.'),
('supabase_edge_invocations','Edge Function invocations','Supabase','Free (reference — verify actual organization plan)',500000,'invocations','organization_monthly',80,'Published Supabase Free-plan allowance; invocation count requires provider Usage/Logs data',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Do not treat app table counts as Edge Function invocations.'),
('supabase_realtime_messages','Realtime messages','Supabase','Free (reference — verify actual organization plan)',2000000,'messages','organization_monthly',80,'Published Supabase Free-plan allowance; current dashboard shows app message rows as a proxy only',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Database chat message rows are not the same as billed Realtime messages.'),
('supabase_realtime_peak','Realtime peak connections','Supabase','Free (reference — verify actual organization plan)',200,'connections','peak',80,'Published Supabase Free-plan allowance; current dashboard does not query provider peak connections',false,'https://supabase.com/dashboard/project/dognojmymhlaewrjqswz/usage','Requires provider dashboard/metrics for the actual peak.'),
('firebase_fcm_per_minute','FCM downstream messages','Firebase','Default project quota (verify in Google Cloud)',600000,'messages','per_minute',80,'Firebase documented default HTTP v1 quota; project quota can differ',false,'https://console.cloud.google.com/apis/api/fcm.googleapis.com/quotas?project=hearttalk0169','Dashboard can show campaign accepted-send totals, not a true rolling one-minute quota counter.'),
('metered_turn_gb','TURN relay data','Metered','Plan-specific',NULL,'GB','billing_cycle',80,'Not connected to a live usage endpoint until METERED_TURN_API_KEY is configured',false,'https://dashboard.metered.ca/','Calls currently use Google/Cloudflare STUN in the active WebRTC path; Metered TURN is not currently selected by the client.'),
('livekit_room_minutes','LiveKit Room minutes','LiveKit','Plan-specific',NULL,'participant_minutes','billing_cycle',80,'Actual provider usage requires LiveKit Cloud analytics access; DB room duration is only an app-side proxy',false,'https://cloud.livekit.io/','Live Rooms use the LiveKit token service. Provider bandwidth is not measured by this database.'),
('openai_monthly_usd','OpenAI API spend','OpenAI','Organization/project spend limit',NULL,'USD','organization_monthly',80,'Actual costs require an OpenAI Admin API key with usage/cost read permission',false,'https://platform.openai.com/usage','Current code has an AI banner generator; normal voice notes are not sent to OpenAI in the active voice-message flow.'),
('cashfree_api_per_minute','Cashfree API rate limit','Cashfree','Account-specific',NULL,'requests','per_minute',80,'Account-specific rate limit; read it from Cashfree Developer Dashboard',false,'https://merchant.cashfree.com/','HeartTalk can count recorded orders, not the provider account rate-limit quota.'),
('google_play_orders','Google Play coin purchases','Google Play','No fixed app-level monthly order quota configured',NULL,'orders','monthly',80,'Purchase count is measured from HeartTalk payment records; Google Play account limits are not inferred',false,'https://play.google.com/console/','Play Billing release setup/products and internal purchase test remain external release tasks.'),
('github_pages_bandwidth','GitHub Pages bandwidth','GitHub Pages','Plan-specific / soft limits',NULL,'GB','monthly',80,'No live bandwidth API is connected to the Admin dashboard',false,'https://github.com/pakavijaya0169-ux/hearttalk-website/settings/pages','Use GitHub account/repository usage pages for current plan and build usage.'),
('webrtc_call_minutes','WebRTC voice/video calls','WebRTC','Direct peer-to-peer (STUN)',NULL,'minutes','rolling_30_days',80,'App-side billable call duration is measured; peer-to-peer media bytes are not measured by the database',false,'https://webrtc.org/','Current call path uses Google and Cloudflare STUN; it does not currently use a TURN relay.')
ON CONFLICT (service_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.hearttalk_admin_service_usage_snapshot()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_role text;
  v_db_bytes bigint := 0;
  v_storage_bytes bigint := 0;
  v_bucket jsonb := '{}'::jsonb;
  v_metrics jsonb := '{}'::jsonb;
  v_limits jsonb := '[]'::jsonb;
BEGIN
  SELECT r.role INTO v_role
  FROM public.hearttalk_user_roles r
  WHERE r.user_id = auth.uid()
  LIMIT 1;

  IF coalesce(v_role, '') <> 'admin' THEN
    RAISE EXCEPTION 'Admin access required' USING errcode = '42501';
  END IF;

  SELECT pg_catalog.pg_database_size(current_database()) INTO v_db_bytes;

  SELECT coalesce(sum((o.metadata->>'size')::bigint), 0)
  INTO v_storage_bytes
  FROM storage.objects o
  WHERE o.metadata ? 'size'
    AND (o.metadata->>'size') ~ '^[0-9]+$';

  SELECT coalesce(jsonb_object_agg(bucket_id, bytes), '{}'::jsonb)
  INTO v_bucket
  FROM (
    SELECT o.bucket_id, sum((o.metadata->>'size')::bigint) AS bytes
    FROM storage.objects o
    WHERE o.metadata ? 'size'
      AND (o.metadata->>'size') ~ '^[0-9]+$'
    GROUP BY o.bucket_id
  ) b;

  SELECT jsonb_build_object(
    'measured_at', now(),
    'calls_30d', jsonb_build_object(
      'total', count(*) FILTER (WHERE c.created_at >= now() - interval '30 days'),
      'voice', count(*) FILTER (WHERE c.created_at >= now() - interval '30 days' AND lower(c.call_type) = 'voice'),
      'video', count(*) FILTER (WHERE c.created_at >= now() - interval '30 days' AND lower(c.call_type) = 'video'),
      'billable_seconds', coalesce(sum(coalesce(c.billed_seconds,0)) FILTER (WHERE c.created_at >= now() - interval '30 days'),0)
    )
  ) INTO v_metrics
  FROM public.call_sessions c;

  v_metrics := v_metrics || jsonb_build_object(
    'live_rooms_30d', (
      SELECT jsonb_build_object(
        'created', count(*) FILTER (WHERE lr.created_at >= now() - interval '30 days'),
        'active', count(*) FILTER (WHERE lr.status = 'live'),
        'recorded_room_minutes', round(coalesce(sum(extract(epoch FROM (coalesce(lr.ended_at, CASE WHEN lr.status = 'live' THEN now() ELSE lr.created_at END) - lr.created_at)) / 60.0)
          FILTER (WHERE lr.created_at >= now() - interval '30 days' AND (lr.ended_at IS NOT NULL OR lr.status = 'live')),0)::numeric,2)
      )
      FROM public.live_rooms lr
    ),
    'chat_activity_30d', (
      SELECT jsonb_build_object(
        'message_rows', count(*),
        'unique_senders', count(DISTINCT m.sender_id)
      )
      FROM public.messages m
      WHERE m.created_at >= now() - interval '30 days'
    ),
    'presence_activity_30d', (
      SELECT jsonb_build_object('unique_users_seen', count(DISTINCT hp.user_id))
      FROM public.hearttalk_presence hp
      WHERE hp.last_seen >= now() - interval '30 days'
    ),
    'push_campaigns_30d', (
      SELECT jsonb_build_object(
        'campaigns_sent', count(*) FILTER (WHERE pc.sent_at >= now() - interval '30 days'),
        'accepted_sends', coalesce(sum(pc.delivery_count) FILTER (WHERE pc.sent_at >= now() - interval '30 days'),0),
        'failed_sends', coalesce(sum(pc.failure_count) FILTER (WHERE pc.sent_at >= now() - interval '30 days'),0)
      )
      FROM public.hearttalk_push_campaigns pc
    ),
    'payments_30d', (
      SELECT jsonb_build_object(
        'cashfree_orders', count(*) FILTER (WHERE po.provider = 'cashfree'),
        'cashfree_paid_orders', count(*) FILTER (WHERE po.provider = 'cashfree' AND po.status = 'paid'),
        'cashfree_amount_paise', coalesce(sum(po.amount_paise) FILTER (WHERE po.provider = 'cashfree' AND po.status = 'paid'),0),
        'google_play_orders', count(*) FILTER (WHERE po.provider = 'google_play'),
        'google_play_paid_orders', count(*) FILTER (WHERE po.provider = 'google_play' AND po.status = 'paid'),
        'google_play_amount_paise', coalesce(sum(po.amount_paise) FILTER (WHERE po.provider = 'google_play' AND po.status = 'paid'),0),
        'razorpay_orders', count(*) FILTER (WHERE po.provider = 'razorpay')
      )
      FROM public.payment_orders po
      WHERE po.created_at >= now() - interval '30 days'
    ),
    'ai_banner_images', (
      SELECT count(*)
      FROM storage.objects so
      WHERE so.bucket_id = 'notification-images'
        AND so.name LIKE 'ai-generated/%'
        AND so.created_at >= now() - interval '30 days'
    ),
    'app_message_rows_are_realtime_proxy', true,
    'presence_users_are_mau_proxy', true
  );

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'service_key',s.service_key,
      'display_name',s.display_name,
      'provider',s.provider,
      'plan_name',s.plan_name,
      'limit_value',s.limit_value,
      'unit',s.unit,
      'period',s.period,
      'warning_percent',s.warning_percent,
      'limit_source',s.limit_source,
      'plan_verified',s.plan_verified,
      'dashboard_url',s.dashboard_url,
      'notes',s.notes,
      'updated_at',s.updated_at
    ) ORDER BY s.provider, s.display_name),'[]'::jsonb)
  INTO v_limits
  FROM public.hearttalk_service_limit_settings s;

  RETURN jsonb_build_object(
    'measured_at', now(),
    'database_bytes', v_db_bytes,
    'storage_bytes', v_storage_bytes,
    'storage_by_bucket_bytes', v_bucket,
    'metrics', v_metrics,
    'limits', v_limits,
    'provider_metrics', jsonb_build_object(
      'supabase_egress', 'Not measured by this PostgreSQL snapshot',
      'supabase_edge_invocations', 'Not measured by this PostgreSQL snapshot',
      'supabase_realtime_billed_messages', 'Not measured; chat message rows are an app-side proxy',
      'supabase_billed_mau', 'Not measured; presence users are an app-side proxy',
      'firebase_fcm_rolling_minute', 'Not measured; campaign accepted-send totals are not a rolling minute quota counter',
      'livekit_provider_bandwidth', 'Not measured; room duration is an app-side proxy',
      'metered_turn', 'Requires optional server-side Metered API integration'
    )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.hearttalk_admin_update_service_limit(
  p_service_key text,
  p_plan_name text,
  p_limit_value numeric,
  p_unit text,
  p_period text,
  p_warning_percent numeric,
  p_limit_source text,
  p_plan_verified boolean,
  p_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_role text;
  v_row public.hearttalk_service_limit_settings%rowtype;
BEGIN
  SELECT r.role INTO v_role
  FROM public.hearttalk_user_roles r
  WHERE r.user_id = auth.uid()
  LIMIT 1;

  IF coalesce(v_role, '') <> 'admin' THEN
    RAISE EXCEPTION 'Admin access required' USING errcode = '42501';
  END IF;
  IF p_service_key IS NULL OR length(p_service_key) > 80
     OR p_unit IS NULL OR length(p_unit) > 40
     OR p_period IS NULL OR length(p_period) > 40
     OR p_warning_percent < 50 OR p_warning_percent > 99
     OR (p_limit_value IS NOT NULL AND p_limit_value < 0) THEN
    RAISE EXCEPTION 'Invalid service limit settings' USING errcode = '22023';
  END IF;

  UPDATE public.hearttalk_service_limit_settings
  SET plan_name = nullif(left(coalesce(p_plan_name,''),120),''),
      limit_value = p_limit_value,
      unit = left(p_unit,40),
      period = left(p_period,40),
      warning_percent = p_warning_percent,
      limit_source = left(coalesce(p_limit_source,''),240),
      plan_verified = coalesce(p_plan_verified,false),
      notes = nullif(left(coalesce(p_notes,''),1000),''),
      updated_by = auth.uid(),
      updated_at = now()
  WHERE service_key = p_service_key
  RETURNING * INTO v_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown service key' USING errcode = '22023';
  END IF;

  RETURN jsonb_build_object(
    'success',true,
    'service_key',v_row.service_key,
    'updated_at',v_row.updated_at
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.hearttalk_admin_service_usage_snapshot() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.hearttalk_admin_service_usage_snapshot() TO authenticated;
REVOKE ALL ON FUNCTION public.hearttalk_admin_update_service_limit(text,text,numeric,text,text,numeric,text,boolean,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.hearttalk_admin_update_service_limit(text,text,numeric,text,text,numeric,text,boolean,text) TO authenticated;
