//+------------------------------------------------------------------+
//|  AmoralicLicense.mqh                                             |
//|  Kiểm tra license online cho EA Amoralic (Supabase RPC)          |
//|                                                                  |
//|  - Gắn license với số tài khoản MT5 (server tự gắn lần đầu)      |
//|  - Phản hồi được ký HMAC-SHA256 + nonce → chống giả server       |
//|  - Mất mạng: vẫn chạy trong thời gian ân hạn (mặc định 24h)      |
//|  - License hết hạn / bị khóa: EA ngừng MỞ LỆNH MỚI               |
//|    (không tự đóng lệnh đang chạy)                                |
//+------------------------------------------------------------------+
#ifndef AMORALIC_LICENSE_MQH
#define AMORALIC_LICENSE_MQH

//--- Điền 3 giá trị này (hoặc #define trước khi #include)
#ifndef AML_API_URL
#define AML_API_URL     "https://okhvwdzhxyskmxckdqam.supabase.co"
#endif
#ifndef AML_ANON_KEY
#define AML_ANON_KEY    "sb_publishable_6iCApdhAtJVnKonvUVJbUA_OpyW5lMB"
#endif
#ifndef AML_DB_SCHEMA
#define AML_DB_SCHEMA   "amoralic"                    // schema riêng trên Supabase
#endif
#ifndef AML_SECRET
#define AML_SECRET      "YOUR_LICENSE_HMAC_SECRET"   // Admin > Cài đặt > License secret
#endif

//--- Tùy chỉnh
#ifndef AML_RECHECK_SEC
#define AML_RECHECK_SEC 21600     // kiểm tra lại mỗi 6 giờ
#endif
#ifndef AML_RETRY_SEC
#define AML_RETRY_SEC   300       // lỗi mạng: thử lại sau 5 phút
#endif
#ifndef AML_GRACE_SEC
#define AML_GRACE_SEC   86400     // ân hạn khi mất mạng: 24 giờ
#endif
// #define AML_BLOCK_TESTER        // bỏ comment nếu KHÔNG cho chạy Strategy Tester

//+------------------------------------------------------------------+
//| SHA-256 / HMAC                                                    |
//+------------------------------------------------------------------+
bool AmlSha256(const uchar &data[], uchar &out[])
  {
   uchar nokey[];
   return(CryptEncode(CRYPT_HASH_SHA256, data, nokey, out) == 32);
  }

void AmlStrToBytes(const string s, uchar &out[])
  {
   int n = StringToCharArray(s, out, 0, WHOLE_ARRAY, CP_UTF8);
   if(n > 0 && out[n - 1] == 0) ArrayResize(out, n - 1);   // bỏ ký tự kết thúc \0
  }

string AmlHmacSha256Hex(const string keyStr, const string msgStr)
  {
   uchar key[], msg[], k0[64], inner[], outer[], ih[], oh[];
   AmlStrToBytes(keyStr, key);
   AmlStrToBytes(msgStr, msg);

   if(ArraySize(key) > 64)
     {
      uchar hk[];
      AmlSha256(key, hk);
      ArrayFree(key);
      ArrayCopy(key, hk);
     }
   ArrayInitialize(k0, 0);
   ArrayCopy(k0, key, 0, 0, ArraySize(key));

   int ml = ArraySize(msg);
   ArrayResize(inner, 64 + ml);
   for(int i = 0; i < 64; i++) inner[i] = (uchar)(k0[i] ^ 0x36);
   for(int i = 0; i < ml; i++) inner[64 + i] = msg[i];
   if(!AmlSha256(inner, ih)) return("");

   ArrayResize(outer, 96);
   for(int i = 0; i < 64; i++) outer[i] = (uchar)(k0[i] ^ 0x5c);
   for(int i = 0; i < 32; i++) outer[64 + i] = ih[i];
   if(!AmlSha256(outer, oh)) return("");

   string hex = "";
   for(int i = 0; i < 32; i++) hex += StringFormat("%02x", oh[i]);
   return(hex);
  }

//+------------------------------------------------------------------+
//| JSON tối giản (đọc phản hồi phẳng của license_check)             |
//+------------------------------------------------------------------+
int AmlJsonValuePos(const string json, const string key)
  {
   int p = StringFind(json, "\"" + key + "\"");
   if(p < 0) return(-1);
   p = StringFind(json, ":", p);
   if(p < 0) return(-1);
   p++;
   while(p < StringLen(json) && StringGetCharacter(json, p) == ' ') p++;
   return(p);
  }

string AmlJsonRaw(const string json, const string key)
  {
   int p = AmlJsonValuePos(json, key);
   if(p < 0) return("");
   if(StringGetCharacter(json, p) == '"')
     {
      int e = StringFind(json, "\"", p + 1);
      return(e < 0 ? "" : StringSubstr(json, p + 1, e - p - 1));
     }
   int e = p;
   while(e < StringLen(json))
     {
      ushort c = StringGetCharacter(json, e);
      if(c == ',' || c == '}' || c == ' ') break;
      e++;
     }
   return(StringSubstr(json, p, e - p));
  }

string AmlClean(string s)
  {
   StringReplace(s, "\"", "");
   StringReplace(s, "\\", "");
   return(s);
  }

//+------------------------------------------------------------------+
//| Lớp license                                                       |
//+------------------------------------------------------------------+
class CAmoralicLicense
  {
private:
   string            m_key;
   string            m_bot;
   string            m_version;
   string            m_account;
   bool              m_valid;
   bool              m_tester;
   datetime          m_lastOk;       // lần cuối server xác nhận hợp lệ
   datetime          m_nextCheck;
   datetime          m_expires;      // 0 = vĩnh viễn
   string            m_msg;
   string            m_lastShown;

   string            CacheFile(void) { return("Amoralic\\lic_" + m_bot + "_" + m_account + ".dat"); }
   void              SaveCache(void);
   void              LoadCache(void);
   int               Request(string &reason);
   string            Translate(const string code);

public:
                     CAmoralicLicense(void) : m_valid(false), m_tester(false), m_lastOk(0),
                     m_nextCheck(0), m_expires(0), m_msg(""), m_lastShown("") {}
   bool              Init(string key, const string botSlug, const string version);
   bool              IsValid(void);              // gọi trong OnTick/OnTimer — tự kiểm tra lại khi tới hạn
   bool              Allowed(void)  { return(m_valid && (m_expires == 0 || TimeGMT() < m_expires)); } // không gọi mạng — dùng trong OnTick
   string            Message(void)  { return(m_msg); }
   datetime          Expires(void)  { return(m_expires); }
   string            StatusLine(void);
  };

//--- lưu thời điểm OK gần nhất, có ký để không sửa tay được
void CAmoralicLicense::SaveCache(void)
  {
   string body = IntegerToString((long)m_lastOk) + "|" + IntegerToString((long)m_expires);
   string sig  = AmlHmacSha256Hex(AML_SECRET, "cache|" + m_key + "|" + m_account + "|" + body);
   int h = FileOpen(CacheFile(), FILE_WRITE | FILE_TXT | FILE_COMMON | FILE_ANSI);
   if(h == INVALID_HANDLE) return;
   FileWriteString(h, body + "|" + sig);
   FileClose(h);
  }

void CAmoralicLicense::LoadCache(void)
  {
   if(!FileIsExist(CacheFile(), FILE_COMMON)) return;
   int h = FileOpen(CacheFile(), FILE_READ | FILE_TXT | FILE_COMMON | FILE_ANSI);
   if(h == INVALID_HANDLE) return;
   string line = FileReadString(h);
   FileClose(h);
   string parts[];
   if(StringSplit(line, '|', parts) != 3) return;
   string body = parts[0] + "|" + parts[1];
   if(AmlHmacSha256Hex(AML_SECRET, "cache|" + m_key + "|" + m_account + "|" + body) != parts[2]) return;
   datetime ok = (datetime)StringToInteger(parts[0]);
   if(ok > TimeGMT() + 600) return;                 // thời gian tương lai → bỏ
   m_lastOk  = ok;
   m_expires = (datetime)StringToInteger(parts[1]);
  }

string CAmoralicLicense::Translate(const string code)
  {
   if(code == "invalid_key")   return("License key không đúng");
   if(code == "wrong_bot")     return("Key này không dành cho bot " + m_bot);
   if(code == "expired")       return("License đã hết hạn — vui lòng gia hạn");
   if(code == "suspended")     return("License đang bị tạm khóa");
   if(code == "revoked")       return("License đã bị thu hồi");
   if(code == "account_limit") return("Đã đủ số tài khoản MT5 cho key này");
   if(code == "no_account")    return("Không đọc được số tài khoản MT5");
   return(code);
  }

//--- 1 = hợp lệ, 0 = server từ chối, -1 = lỗi mạng / phản hồi không tin cậy
int CAmoralicLicense::Request(string &reason)
  {
   string nonce = IntegerToString(GetTickCount()) + IntegerToString(MathRand()) + IntegerToString((long)TimeLocal());
   string url   = AML_API_URL + "/rest/v1/rpc/license_check";
   string hdr   = "Content-Type: application/json\r\nContent-Profile: " + AML_DB_SCHEMA +
                  "\r\napikey: " + AML_ANON_KEY + "\r\n";
   string body  = StringFormat("{\"p_key\":\"%s\",\"p_bot\":\"%s\",\"p_account\":\"%s\",\"p_server\":\"%s\",\"p_nonce\":\"%s\",\"p_version\":\"%s\"}",
                               AmlClean(m_key), AmlClean(m_bot), m_account,
                               AmlClean(AccountInfoString(ACCOUNT_SERVER)), nonce, AmlClean(m_version));
   uchar post[], result[];
   string resHdr;
   AmlStrToBytes(body, post);

   ResetLastError();
   int code = WebRequest("POST", url, hdr, 7000, post, result, resHdr);
   if(code == -1)
     {
      int err = GetLastError();
      if(err == 4014)
         reason = "Chưa cho phép WebRequest: Tools > Options > Expert Advisors > thêm " + AML_API_URL;
      else
         reason = "Không kết nối được máy chủ license (lỗi " + IntegerToString(err) + ")";
      return(-1);
     }
   string resp = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   if(code != 200) { reason = "Máy chủ license trả lỗi HTTP " + IntegerToString(code); return(-1); }

   string okS  = AmlJsonRaw(resp, "ok");
   string msg  = AmlJsonRaw(resp, "msg");
   string expS = AmlJsonRaw(resp, "exp");
   string tsS  = AmlJsonRaw(resp, "ts");
   string sig  = AmlJsonRaw(resp, "sig");
   bool   ok   = (okS == "true");

   string key  = m_key;
   string signedStr = (ok ? "1" : "0") + "|" + key + "|" + m_account + "|" + expS + "|" + nonce + "|" + tsS;
   if(sig == "" || AmlHmacSha256Hex(AML_SECRET, signedStr) != sig)
     { reason = "Phản hồi license không hợp lệ (sai chữ ký)"; return(-1); }
   if(MathAbs((long)TimeGMT() - StringToInteger(tsS)) > 900)
     { reason = "Đồng hồ máy lệch quá 15 phút so với máy chủ"; return(-1); }

   m_expires = (datetime)StringToInteger(expS);
   if(!ok) { reason = Translate(msg); return(0); }
   reason = "";
   return(1);
  }

bool CAmoralicLicense::Init(string key, const string botSlug, const string version)
  {
   StringTrimLeft(key);
   StringTrimRight(key);
   StringToUpper(key);
   m_key     = key;
   m_bot     = botSlug;
   m_version = version;
   m_account = IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
   m_tester  = (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION);

   if(m_tester)
     {
#ifdef AML_BLOCK_TESTER
      m_valid = false; m_msg = "Bot không hỗ trợ chạy trong Strategy Tester";
#else
      m_valid = true;  m_msg = "Strategy Tester — bỏ qua kiểm tra license";
#endif
      return(m_valid);
     }
   if(m_key == "") { m_valid = false; m_msg = "Chưa nhập License Key"; Print("[License] ", m_msg); return(false); }

   LoadCache();
   m_nextCheck = 0;
   return(IsValid());
  }

bool CAmoralicLicense::IsValid(void)
  {
   if(m_tester) return(m_valid);
   if(m_key == "") return(false);

   datetime now = TimeGMT();
   if(now >= m_nextCheck)
     {
      string reason;
      int r = Request(reason);
      if(r == 1)
        {
         m_valid = true; m_lastOk = now; m_nextCheck = now + AML_RECHECK_SEC;
         m_msg = (m_expires == 0) ? "License hợp lệ — vĩnh viễn"
                 : "License hợp lệ đến " + TimeToString(m_expires + (TimeLocal() - TimeGMT()), TIME_DATE | TIME_MINUTES);
         SaveCache();
        }
      else if(r == 0)
        {
         m_valid = false; m_lastOk = 0; m_nextCheck = now + AML_RETRY_SEC; m_msg = reason;
         SaveCache();
        }
      else
        {
         m_nextCheck = now + AML_RETRY_SEC;
         bool inGrace = (m_lastOk > 0 && now - m_lastOk < AML_GRACE_SEC &&
                         (m_expires == 0 || now < m_expires));
         m_valid = inGrace;
         m_msg   = inGrace ? reason + " — đang chạy chế độ ân hạn" : reason;
        }
     }
   else if(m_valid && m_expires > 0 && now >= m_expires)
     {
      m_valid = false; m_msg = "License đã hết hạn — vui lòng gia hạn";
     }

   if(m_msg != m_lastShown)
     {
      Print("[License] ", m_msg);
      if(!m_valid) Alert(m_bot, ": ", m_msg);
      m_lastShown = m_msg;
     }
   return(m_valid);
  }

string CAmoralicLicense::StatusLine(void)
  {
   return((m_valid ? "LICENSE OK" : "LICENSE KHÓA") + " | " + m_msg);
  }

#endif
//+------------------------------------------------------------------+
