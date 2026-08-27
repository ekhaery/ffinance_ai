import { createClient } from '@supabase/supabase-js'

// Falls back to the app's own origin, where a route handler at /rest/v1/*
// proxies to the local PostgREST instance. Keeps the app portable across
// whatever host/port it is served from.
const supabaseUrl =
  process.env.NEXT_PUBLIC_SUPABASE_URL ||
  (typeof window !== 'undefined' ? window.location.origin : 'http://127.0.0.1:3000')

const supabaseAnonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!

export const supabase = createClient(supabaseUrl, supabaseAnonKey, {
  auth: { persistSession: false, autoRefreshToken: false },
})
