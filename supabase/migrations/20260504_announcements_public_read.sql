-- 公告表：所有人（含未登录）可读，管理员负责写入
DROP POLICY IF EXISTS announcements_public_select ON public.announcements;

CREATE POLICY announcements_public_select
ON public.announcements
FOR SELECT
TO anon, authenticated
USING (true);
