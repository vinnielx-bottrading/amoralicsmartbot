//+------------------------------------------------------------------+
//|  Example_LicensedEA.mq5 — mẫu gắn license vào EA có sẵn          |
//+------------------------------------------------------------------+
#property strict
#property version "1.00"

// 1) Khai báo thông tin máy chủ (lấy ở Admin > Cài đặt)
#define AML_API_URL   "https://okhvwdzhxyskmxckdqam.supabase.co"
#define AML_ANON_KEY  "sb_publishable_6iCApdhAtJVnKonvUVJbUA_OpyW5lMB"
#define AML_SECRET    "YOUR_LICENSE_HMAC_SECRET"
#include "AmoralicLicense.mqh"

// 2) Mã bot phải trùng cột "slug" của bot trên website
#define BOT_SLUG      "queen-hedge"
#define BOT_VERSION   "1.0"

input string InpLicenseKey = "";     // License Key (AMRL-XXXX-XXXX-XXXX)
// ... các input khác của EA

CAmoralicLicense g_license;

int OnInit()
  {
   g_license.Init(InpLicenseKey, BOT_SLUG, BOT_VERSION);
   EventSetTimer(60);                 // kiểm tra license trong OnTimer, không chặn OnTick
   // Không return INIT_FAILED khi license lỗi để EA vẫn quản lý lệnh đang mở
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

void OnTimer()
  {
   g_license.IsValid();
   Comment(g_license.StatusLine());
  }

void OnTick()
  {
   bool canOpenNew = g_license.Allowed();   // đọc trạng thái đã lưu, không gọi mạng

   // --- Quản lý lệnh đang mở (trailing, đóng basket, hedge...) luôn chạy
   // ManageOpenPositions();

   // --- Chỉ mở lệnh mới khi license hợp lệ
   if(!canOpenNew) return;
   // CheckEntrySignals();
  }
//+------------------------------------------------------------------+
