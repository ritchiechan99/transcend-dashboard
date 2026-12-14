// Transcend live dashboard settings.
//
// Paste two values from your Supabase project (Project Settings > API Keys, and the Project URL
// shown on the project's home page or under Data API):
//
//   url: the Project URL, e.g. "https://abcdefghijklmnop.supabase.co"
//   key: the PUBLISHABLE key, which starts with "sb_publishable_"
//
// NEVER paste the secret key ("sb_secret_..." or the old "service_role" key) here. This file is
// public on GitHub Pages: anyone can read it. The publishable key is meant to be public; the
// database rules from supabase_setup.sql only let it read and add rows.
//
// Leave both empty to run the page in DEMO mode with generated sample data.
// Add ?demo=1 to the page address to force demo mode even when these are filled in.
window.TRANSCEND_DASHBOARD = {
  url: "https://frorrwhczocchbwgfcuk.supabase.co",
  key: "sb_publishable_QRZTqp_enOW4aiu7CCSqrw_rg1-m9lg"
};
