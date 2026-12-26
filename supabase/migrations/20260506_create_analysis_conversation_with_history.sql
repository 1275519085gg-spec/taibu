-- 创建 AI 分析对话并关联历史记录的事务性 RPC 函数
-- 用于六爻、塔罗、MBTI、合盘、奇门、大六壬、面相、手相等占术 AI 分析结果的持久化
-- 以 SECURITY DEFINER 运行，绕过 RLS，仅供服务端调用

CREATE OR REPLACE FUNCTION public.create_analysis_conversation_with_history_as_service(
    p_user_id        uuid,
    p_source_type    text,
    p_source_data    jsonb,
    p_title          text,
    p_personality    text,
    p_messages       jsonb,
    p_history_type   text,
    p_history_payload jsonb
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_conversation_id uuid;
    v_message         jsonb;
    v_idx             integer := 0;
    v_record_id       uuid;
    v_ts              timestamptz;
    v_metadata        jsonb;
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' AND NOT public.is_admin_user() THEN
        RAISE EXCEPTION 'Administrator privileges required' USING ERRCODE = '42501';
    END IF;

    -- 1. 创建对话记录
    INSERT INTO public.conversations (user_id, personality, title, source_type, source_data)
    VALUES (p_user_id, p_personality, p_title, p_source_type, p_source_data)
    RETURNING id INTO v_conversation_id;

    -- 2. 插入消息记录
    FOR v_message IN SELECT value FROM jsonb_array_elements(p_messages)
    LOOP
        v_ts := COALESCE(
            CASE
                WHEN v_message->>'createdAt' IS NOT NULL AND v_message->>'createdAt' <> ''
                    THEN (v_message->>'createdAt')::timestamptz
                ELSE NULL
            END,
            now()
        );

        v_metadata := jsonb_strip_nulls(jsonb_build_object(
            'model',     v_message->'model',
            'reasoning', v_message->'reasoning',
            'createdAt', v_message->'createdAt'
        ));

        INSERT INTO public.conversation_messages (
            conversation_id,
            sequence,
            message_id,
            role,
            content,
            metadata,
            created_at
        ) VALUES (
            v_conversation_id,
            v_idx,
            COALESCE(v_message->>'id', gen_random_uuid()::text),
            COALESCE(v_message->>'role', 'assistant'),
            COALESCE(v_message->>'content', ''),
            COALESCE(v_metadata, '{}'::jsonb),
            v_ts
        );
        v_idx := v_idx + 1;
    END LOOP;

    -- 3. 根据历史类型关联或新建占术记录
    CASE p_history_type

        WHEN 'liuyao' THEN
            v_record_id := (p_history_payload->>'divination_id')::uuid;
            IF v_record_id IS NOT NULL THEN
                UPDATE public.liuyao_divinations
                SET conversation_id = v_conversation_id
                WHERE id = v_record_id AND user_id = p_user_id;
            END IF;

        WHEN 'daliuren' THEN
            v_record_id := (p_history_payload->>'divination_id')::uuid;
            IF v_record_id IS NOT NULL THEN
                UPDATE public.daliuren_divinations
                SET conversation_id = v_conversation_id
                WHERE id = v_record_id AND user_id = p_user_id;
            END IF;

        WHEN 'tarot' THEN
            v_record_id := (p_history_payload->>'reading_id')::uuid;
            IF v_record_id IS NOT NULL THEN
                UPDATE public.tarot_readings
                SET conversation_id = v_conversation_id
                WHERE id = v_record_id AND user_id = p_user_id;
            END IF;

        WHEN 'mbti' THEN
            v_record_id := (p_history_payload->>'reading_id')::uuid;
            IF v_record_id IS NOT NULL THEN
                UPDATE public.mbti_readings
                SET conversation_id = v_conversation_id
                WHERE id = v_record_id AND user_id = p_user_id;
            END IF;

        WHEN 'hepan' THEN
            v_record_id := (p_history_payload->>'chart_id')::uuid;
            IF v_record_id IS NOT NULL THEN
                UPDATE public.hepan_charts
                SET conversation_id = v_conversation_id
                WHERE id = v_record_id AND user_id = p_user_id;
            END IF;

        WHEN 'qimen' THEN
            v_record_id := (p_history_payload->>'chart_id')::uuid;
            IF v_record_id IS NOT NULL THEN
                UPDATE public.qimen_charts
                SET conversation_id = v_conversation_id
                WHERE id = v_record_id AND user_id = p_user_id;
            END IF;

        WHEN 'face' THEN
            -- 面相分析无预存记录，新建关联记录
            INSERT INTO public.face_readings (user_id, analysis_type, conversation_id)
            VALUES (
                p_user_id,
                COALESCE(p_history_payload->>'analysis_type', 'full'),
                v_conversation_id
            );

        WHEN 'palm' THEN
            -- 手相分析无预存记录，新建关联记录
            INSERT INTO public.palm_readings (user_id, analysis_type, hand_type, conversation_id)
            VALUES (
                p_user_id,
                COALESCE(p_history_payload->>'analysis_type', 'full'),
                COALESCE(p_history_payload->>'hand_type', 'left'),
                v_conversation_id
            );

        ELSE
            -- 未知类型或无可关联记录：仅创建对话，不做额外操作
            NULL;

    END CASE;

    RETURN v_conversation_id::text;
END;
$$;

-- 允许 service_role（生产服务端）和 authenticated（系统管理员会话）调用，撤销匿名访问
REVOKE EXECUTE ON FUNCTION public.create_analysis_conversation_with_history_as_service(
    uuid, text, jsonb, text, text, jsonb, text, jsonb
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_analysis_conversation_with_history_as_service(
    uuid, text, jsonb, text, text, jsonb, text, jsonb
) TO service_role;
GRANT EXECUTE ON FUNCTION public.create_analysis_conversation_with_history_as_service(
    uuid, text, jsonb, text, text, jsonb, text, jsonb
) TO authenticated;
