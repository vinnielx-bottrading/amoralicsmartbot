# AMORALIC SMART BOT

Website bán / cho thuê bot MT5. Khách chốt đơn qua Zalo, license tự kiểm tra online.

```
index.html               Trang bán (VI/EN): danh mục bot, đặt đơn, tài khoản khách
admin.html               Quản trị: duyệt đơn, license, bot & gói giá, khách, nhật ký, cài đặt
config.js                URL + anon key Supabase (để trống = chế độ DEMO)
supabase/schema.sql      Bảng, RLS, RPC, storage
mql5/AmoralicLicense.mqh Module license gắn vào EA
mql5/Example_LicensedEA.mq5  Mẫu cách gắn
```

## Triển khai (dùng chung project Supabase với dự án khác)

Mọi bảng, hàm nằm trong schema riêng `amoralic`, bucket tên `amoralic-bot-files` / `amoralic-bot-source`
→ không đụng tới dữ liệu dự án khác. Tài khoản đăng nhập (Auth) là dùng chung.

1. Supabase > SQL Editor → chạy toàn bộ `supabase/schema.sql` (chạy lại nhiều lần vẫn an toàn).
2. Project Settings > **Data API** > **Exposed schemas** → thêm `amoralic` → Save.
3. Authentication > URL Configuration > **Redirect URLs** → thêm domain Vercel của web này
   (giữ nguyên Site URL của dự án cũ).
4. `config.js` đã điền sẵn URL + publishable key.
5. Đẩy lên GitHub → import vào Vercel (không cần build).
6. Đăng ký tài khoản trên web, rồi chạy trong SQL Editor:
   `update amoralic.profiles set role = 'admin' where email = 'email-cua-ban';`
7. Admin > Cài đặt: kiểm tra Zalo, điền ngân hàng + mã BIN (VietQR).
8. Admin > Bot & Gói giá: thêm bot, gói giá, tải `.ex5`. Admin > Kho mã nguồn: lưu `.mq5` theo phiên bản.

## Gắn license vào EA

1. Admin > Cài đặt > **Hiện secret** → chép 3 dòng `#define` lên đầu file EA.
2. `#include "AmoralicLicense.mqh"`, thêm input `InpLicenseKey`.
3. `OnInit`: `g_license.Init(InpLicenseKey, "slug-bot", "1.0");`
   `OnTimer`: `g_license.IsValid();`
   `OnTick`: chỉ mở lệnh mới khi `g_license.Allowed()`.
4. Compile ra `.ex5` → tải lên ở admin. **Không bao giờ phát file .mq5.**

Cơ chế: lần chạy đầu, key tự gắn số tài khoản MT5 (đến giới hạn của gói). EA kiểm tra lại mỗi 6 giờ;
mất mạng vẫn chạy 24 giờ ân hạn. Phản hồi máy chủ được ký HMAC-SHA256 kèm nonce nên không thể giả server.
Khi hết hạn / bị khóa, EA ngừng mở lệnh mới nhưng vẫn quản lý lệnh đang mở. Strategy Tester được phép chạy
(bỏ comment `AML_BLOCK_TESTER` nếu muốn chặn).

## Dùng thử

Mỗi bot có ô **Số ngày dùng thử** trong Admin > Bot (mặc định 7, nhập 0 để tắt).
Khách đăng nhập → bấm “Dùng thử ngay” → nhập số TK MT5 → nhận key ngay, không cần duyệt.
Chặn lặp: mỗi khách 1 lần / bot và mỗi số TK MT5 1 lần / bot. Hết hạn thử, khách bấm Gia hạn
trên chính key đó → đơn được duyệt sẽ chuyển key từ “Dùng thử” sang “Thuê”.

Giá thuê / mua do bạn nhập ở Admin > Bot & Gói giá (giá trong chế độ demo chỉ là mẫu).

## Luồng bán hàng

Khách chọn gói → nhập TK MT5 → tạo đơn (mã `AMyymmddXXXX`) → chuyển khoản đúng nội dung → gửi Zalo →
bạn mở Admin > Đơn hàng > **Duyệt** → key được tạo (hoặc cộng thêm hạn nếu là đơn gia hạn) →
sao chép tin nhắn mẫu gửi khách. Khách thấy key + nút tải bot trong Tài khoản.

Cần đổi TK MT5 cho khách: License > Sửa → xóa ô tài khoản (reset), khách chạy lại sẽ tự gắn.
