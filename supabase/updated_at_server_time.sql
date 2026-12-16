-- 让 progress.updated_at 一律由数据库服务端时间生成
-- 作用：避免设备时钟不准导致「谁更新的」判断出错、以及同步基准漂移
-- 执行方式：Supabase Dashboard → SQL Editor → 粘贴本文件全部内容 → Run

-- 1) 列默认值改为服务端 now()
ALTER TABLE IF EXISTS public.progress
    ALTER COLUMN updated_at SET DEFAULT now();

-- 2) 任何写入都由服务端覆盖 updated_at
CREATE OR REPLACE FUNCTION public.touch_progress_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_progress_updated_at ON public.progress;
CREATE TRIGGER trg_progress_updated_at
    BEFORE INSERT OR UPDATE ON public.progress
    FOR EACH ROW
    EXECUTE FUNCTION public.touch_progress_updated_at();

-- 3) 验证（应看到 now() 生成的时间，且已存在用户的 updated_at 保持原值）
-- SELECT user_name, updated_at FROM public.progress ORDER BY updated_at DESC LIMIT 5;
