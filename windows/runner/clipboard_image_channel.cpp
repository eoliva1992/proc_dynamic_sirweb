#include "clipboard_image_channel.h"

#include <windows.h>
#include <objidl.h>
#include <shellapi.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <cwctype>
#include <limits>
#include <string>
#include <vector>

namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus

#include <gdiplus.h>

#include <flutter/standard_method_codec.h>

namespace {

constexpr char kChannelName[] = "sirweb/clipboard_image";
constexpr uint64_t kMaxOutputImageBytes = 25ULL * 1024ULL * 1024ULL;  // 25 MB
constexpr uint64_t kMaxRawDibBytes = 64ULL * 1024ULL * 1024ULL;       // 64 MB
constexpr int32_t kMaxImageDimension = 16384;
constexpr int kOpenClipboardMaxAttempts = 10;
constexpr DWORD kOpenClipboardRetryDelayMs = 25;

// RAII wrapper for OpenClipboard / CloseClipboard with short retry.
class ScopedClipboardOpen {
 public:
  ScopedClipboardOpen() {
    for (int attempt = 0; attempt < kOpenClipboardMaxAttempts; ++attempt) {
      if (::OpenClipboard(nullptr) != FALSE) {
        opened_ = true;
        return;
      }
      if (attempt + 1 < kOpenClipboardMaxAttempts) {
        ::Sleep(kOpenClipboardRetryDelayMs);
      }
    }
  }

  ~ScopedClipboardOpen() {
    if (opened_) {
      ::CloseClipboard();
    }
  }

  bool is_open() const noexcept { return opened_; }

  ScopedClipboardOpen(const ScopedClipboardOpen&) = delete;
  ScopedClipboardOpen& operator=(const ScopedClipboardOpen&) = delete;

 private:
  bool opened_ = false;
};

// RAII wrapper for GlobalLock / GlobalUnlock.
class ScopedGlobalLock {
 public:
  explicit ScopedGlobalLock(HGLOBAL handle) : handle_(handle) {
    if (handle_ != nullptr) {
      ptr_ = ::GlobalLock(handle_);
    }
  }

  ~ScopedGlobalLock() {
    if (ptr_ != nullptr && handle_ != nullptr) {
      ::GlobalUnlock(handle_);
    }
  }

  const void* data() const noexcept { return ptr_; }

  ScopedGlobalLock(const ScopedGlobalLock&) = delete;
  ScopedGlobalLock& operator=(const ScopedGlobalLock&) = delete;

 private:
  HGLOBAL handle_ = nullptr;
  void* ptr_ = nullptr;
};

// RAII wrapper for COM IStream.
class ScopedIStream {
 public:
  ScopedIStream() = default;
  ~ScopedIStream() { Reset(); }

  IStream** put() noexcept {
    Reset();
    return &stream_;
  }

  IStream* get() const noexcept { return stream_; }

  void Reset() noexcept {
    if (stream_ != nullptr) {
      stream_->Release();
      stream_ = nullptr;
    }
  }

  ScopedIStream(const ScopedIStream&) = delete;
  ScopedIStream& operator=(const ScopedIStream&) = delete;

 private:
  IStream* stream_ = nullptr;
};

// RAII wrapper for Win32 file HANDLE.
class ScopedFileHandle {
 public:
  explicit ScopedFileHandle(HANDLE handle) : handle_(handle) {}
  ~ScopedFileHandle() {
    if (handle_ != INVALID_HANDLE_VALUE && handle_ != nullptr) {
      ::CloseHandle(handle_);
    }
  }

  bool is_valid() const noexcept {
    return handle_ != INVALID_HANDLE_VALUE && handle_ != nullptr;
  }

  HANDLE get() const noexcept { return handle_; }

  ScopedFileHandle(const ScopedFileHandle&) = delete;
  ScopedFileHandle& operator=(const ScopedFileHandle&) = delete;

 private:
  HANDLE handle_ = INVALID_HANDLE_VALUE;
};

// RAII wrapper for GdiplusStartup / GdiplusShutdown.
class ScopedGdiplus {
 public:
  ScopedGdiplus() {
    Gdiplus::GdiplusStartupInput input;
    if (Gdiplus::GdiplusStartup(&token_, &input, nullptr) == Gdiplus::Ok) {
      initialized_ = true;
    }
  }

  ~ScopedGdiplus() {
    if (initialized_) {
      Gdiplus::GdiplusShutdown(token_);
    }
  }

  bool is_initialized() const noexcept { return initialized_; }

  ScopedGdiplus(const ScopedGdiplus&) = delete;
  ScopedGdiplus& operator=(const ScopedGdiplus&) = delete;

 private:
  ULONG_PTR token_ = 0;
  bool initialized_ = false;
};

UINT GetPngClipboardFormat() noexcept {
  static const UINT kPngFormat = ::RegisterClipboardFormatW(L"PNG");
  return kPngFormat;
}

UINT GetMimePngClipboardFormat() noexcept {
  static const UINT kMimePngFormat = ::RegisterClipboardFormatW(L"image/png");
  return kMimePngFormat;
}

UINT GetJfifClipboardFormat() noexcept {
  static const UINT kJfifFormat = ::RegisterClipboardFormatW(L"JFIF");
  return kJfifFormat;
}

UINT GetMimeJpegClipboardFormat() noexcept {
  static const UINT kMimeJpegFormat =
      ::RegisterClipboardFormatW(L"image/jpeg");
  return kMimeJpegFormat;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  const int required = ::WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0,
      nullptr, nullptr);
  if (required <= 0) return {};
  std::string utf8(static_cast<size_t>(required), '\0');
  const int written = ::WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), utf8.data(),
      required, nullptr, nullptr);
  if (written <= 0) return {};
  return utf8;
}

bool IsSupportedImagePath(const std::wstring& path) {
  const size_t dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos || dot + 1 >= path.size()) return false;
  std::wstring ext = path.substr(dot + 1);
  for (wchar_t& ch : ext) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return ext == L"png" || ext == L"jpg" || ext == L"jpeg" || ext == L"gif" ||
         ext == L"webp" || ext == L"bmp";
}

bool IsExistingRegularFile(const std::wstring& path) {
  const DWORD attrs = ::GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES &&
         (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

std::wstring ExtractFileName(const std::wstring& path) {
  const size_t sep = path.find_last_of(L"\\/");
  if (sep == std::wstring::npos) return path;
  return path.substr(sep + 1);
}

bool FindFirstImageInDropList(HDROP hdrop, std::wstring* out_path) {
  if (hdrop == nullptr) return false;
  const UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFFu, nullptr, 0);
  for (UINT i = 0; i < count; ++i) {
    const UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
    if (len == 0 || len > 32767) continue;
    std::wstring path(static_cast<size_t>(len) + 1, L'\0');
    const UINT copied = ::DragQueryFileW(hdrop, i, path.data(), len + 1);
    if (copied == 0) continue;
    path.resize(copied);
    if (IsSupportedImagePath(path) && IsExistingRegularFile(path)) {
      if (out_path != nullptr) {
        *out_path = std::move(path);
      }
      return true;
    }
  }
  return false;
}

bool GetPngEncoderClsid(CLSID* out_clsid) {
  UINT num = 0;
  UINT size = 0;
  if (Gdiplus::GetImageEncodersSize(&num, &size) != Gdiplus::Ok || size == 0) {
    return false;
  }
  std::vector<uint8_t> buffer(size);
  auto* encoders =
      reinterpret_cast<Gdiplus::ImageCodecInfo*>(buffer.data());
  if (Gdiplus::GetImageEncoders(num, size, encoders) != Gdiplus::Ok) {
    return false;
  }
  for (UINT i = 0; i < num; ++i) {
    if (encoders[i].MimeType != nullptr &&
        std::wcscmp(encoders[i].MimeType, L"image/png") == 0) {
      *out_clsid = encoders[i].Clsid;
      return true;
    }
  }
  return false;
}

enum class ReadStatus {
  kOk,
  kNotFound,
  kTooLarge,
  kClipboardBusy,
  kError,
};

struct ClipboardImageResult {
  ReadStatus status = ReadStatus::kNotFound;
  std::vector<uint8_t> bytes;
  std::string file_name;
  std::string error_message;
};

ReadStatus EncodeGdiplusBitmapToPng(Gdiplus::Bitmap* bitmap,
                                    std::vector<uint8_t>* out_png) {
  if (bitmap == nullptr || bitmap->GetLastStatus() != Gdiplus::Ok) {
    return ReadStatus::kError;
  }
  const UINT width = bitmap->GetWidth();
  const UINT height = bitmap->GetHeight();
  if (width == 0 || height == 0 ||
      width > static_cast<UINT>(kMaxImageDimension) ||
      height > static_cast<UINT>(kMaxImageDimension)) {
    return ReadStatus::kTooLarge;
  }

  CLSID png_clsid{};
  if (!GetPngEncoderClsid(&png_clsid)) {
    return ReadStatus::kError;
  }

  ScopedIStream out_stream;
  if (FAILED(::CreateStreamOnHGlobal(nullptr, TRUE, out_stream.put())) ||
      out_stream.get() == nullptr) {
    return ReadStatus::kError;
  }

  if (bitmap->Save(out_stream.get(), &png_clsid, nullptr) != Gdiplus::Ok) {
    return ReadStatus::kError;
  }

  STATSTG stat{};
  if (FAILED(out_stream.get()->Stat(&stat, STATFLAG_NONAME))) {
    return ReadStatus::kError;
  }
  const uint64_t png_size = stat.cbSize.QuadPart;
  if (png_size == 0) {
    return ReadStatus::kError;
  }
  if (png_size > kMaxOutputImageBytes) {
    return ReadStatus::kTooLarge;
  }

  LARGE_INTEGER zero{};
  if (FAILED(out_stream.get()->Seek(zero, STREAM_SEEK_SET, nullptr))) {
    return ReadStatus::kError;
  }

  std::vector<uint8_t> buffer(static_cast<size_t>(png_size));
  ULONG total_read = 0;
  while (total_read < static_cast<ULONG>(png_size)) {
    ULONG chunk = 0;
    const HRESULT hr = out_stream.get()->Read(
        buffer.data() + total_read,
        static_cast<ULONG>(png_size) - total_read, &chunk);
    if (FAILED(hr) || chunk == 0) {
      return ReadStatus::kError;
    }
    total_read += chunk;
  }

  *out_png = std::move(buffer);
  return ReadStatus::kOk;
}

ReadStatus ReadEncodedStreamFromClipboard(UINT format,
                                          std::vector<uint8_t>* out_bytes) {
  if (format == 0 || !::IsClipboardFormatAvailable(format)) {
    return ReadStatus::kNotFound;
  }

  HANDLE hdata = ::GetClipboardData(format);
  if (hdata == nullptr) return ReadStatus::kNotFound;

  const SIZE_T size = ::GlobalSize(hdata);
  if (size == 0) return ReadStatus::kNotFound;
  if (static_cast<uint64_t>(size) > kMaxOutputImageBytes) {
    return ReadStatus::kTooLarge;
  }

  ScopedGlobalLock lock(hdata);
  if (lock.data() == nullptr) return ReadStatus::kError;

  out_bytes->resize(size);
  std::memcpy(out_bytes->data(), lock.data(), size);
  return ReadStatus::kOk;
}

ReadStatus ReadDibFromClipboard(UINT dib_format,
                                std::vector<uint8_t>* out_png) {
  if (!::IsClipboardFormatAvailable(dib_format)) {
    return ReadStatus::kNotFound;
  }

  HANDLE hdata = ::GetClipboardData(dib_format);
  if (hdata == nullptr) return ReadStatus::kNotFound;

  const SIZE_T dib_size = ::GlobalSize(hdata);
  if (dib_size < sizeof(BITMAPINFOHEADER)) return ReadStatus::kError;
  if (static_cast<uint64_t>(dib_size) > kMaxRawDibBytes) {
    return ReadStatus::kTooLarge;
  }

  ScopedGlobalLock lock(hdata);
  if (lock.data() == nullptr) return ReadStatus::kError;

  const auto* header = static_cast<const BITMAPINFOHEADER*>(lock.data());
  if (header->biSize < sizeof(BITMAPINFOHEADER) || header->biSize > dib_size) {
    return ReadStatus::kError;
  }

  const int32_t width = header->biWidth;
  const int64_t raw_height = static_cast<int64_t>(header->biHeight);
  const int64_t abs_height = raw_height < 0 ? -raw_height : raw_height;
  if (width <= 0 || abs_height <= 0 || width > kMaxImageDimension ||
      abs_height > kMaxImageDimension) {
    return ReadStatus::kTooLarge;
  }

  uint64_t palette_bytes = 0;
  if (header->biBitCount <= 8) {
    const uint32_t colors =
        header->biClrUsed != 0 ? header->biClrUsed : (1u << header->biBitCount);
    palette_bytes = static_cast<uint64_t>(colors) * sizeof(RGBQUAD);
  } else if (header->biCompression == BI_BITFIELDS &&
             header->biSize == sizeof(BITMAPINFOHEADER)) {
    palette_bytes = 3ULL * sizeof(DWORD);
  } else if (header->biClrUsed != 0 &&
             header->biSize == sizeof(BITMAPINFOHEADER)) {
    palette_bytes = static_cast<uint64_t>(header->biClrUsed) * sizeof(RGBQUAD);
  }

  const uint64_t header_and_palette =
      static_cast<uint64_t>(header->biSize) + palette_bytes;
  if (header_and_palette > static_cast<uint64_t>(dib_size)) {
    return ReadStatus::kError;
  }

  const uint64_t total_bmp_size =
      sizeof(BITMAPFILEHEADER) + static_cast<uint64_t>(dib_size);
  if (total_bmp_size > std::numeric_limits<DWORD>::max()) {
    return ReadStatus::kTooLarge;
  }

  BITMAPFILEHEADER file_header{};
  file_header.bfType = 0x4D42;  // 'BM'
  file_header.bfSize = static_cast<DWORD>(total_bmp_size);
  file_header.bfOffBits =
      static_cast<DWORD>(sizeof(BITMAPFILEHEADER) + header_and_palette);

  ScopedGdiplus gdiplus;
  if (!gdiplus.is_initialized()) return ReadStatus::kError;

  ScopedIStream in_stream;
  if (FAILED(::CreateStreamOnHGlobal(nullptr, TRUE, in_stream.put())) ||
      in_stream.get() == nullptr) {
    return ReadStatus::kError;
  }

  ULONG written = 0;
  if (FAILED(in_stream.get()->Write(
          &file_header, static_cast<ULONG>(sizeof(file_header)), &written)) ||
      written != sizeof(file_header)) {
    return ReadStatus::kError;
  }

  const auto* dib_bytes = static_cast<const uint8_t*>(lock.data());
  size_t remaining = dib_size;
  size_t offset = 0;
  while (remaining > 0) {
    const ULONG chunk =
        static_cast<ULONG>((std::min)(remaining, static_cast<size_t>(1 << 20)));
    ULONG chunk_written = 0;
    if (FAILED(in_stream.get()->Write(dib_bytes + offset, chunk,
                                      &chunk_written)) ||
        chunk_written != chunk) {
      return ReadStatus::kError;
    }
    offset += chunk;
    remaining -= chunk;
  }

  LARGE_INTEGER zero{};
  if (FAILED(in_stream.get()->Seek(zero, STREAM_SEEK_SET, nullptr))) {
    return ReadStatus::kError;
  }

  // Ensure Bitmap is destroyed before in_stream is released.
  std::unique_ptr<Gdiplus::Bitmap> bitmap(
      Gdiplus::Bitmap::FromStream(in_stream.get(), FALSE));
  return EncodeGdiplusBitmapToPng(bitmap.get(), out_png);
}

ReadStatus ReadHBitmapFromClipboard(std::vector<uint8_t>* out_png) {
  if (!::IsClipboardFormatAvailable(CF_BITMAP)) {
    return ReadStatus::kNotFound;
  }
  HBITMAP hbitmap = static_cast<HBITMAP>(::GetClipboardData(CF_BITMAP));
  if (hbitmap == nullptr) return ReadStatus::kNotFound;

  BITMAP bm{};
  if (::GetObjectW(hbitmap, sizeof(bm), &bm) == 0) {
    return ReadStatus::kError;
  }
  if (bm.bmWidth <= 0 || bm.bmHeight <= 0 || bm.bmWidth > kMaxImageDimension ||
      bm.bmHeight > kMaxImageDimension) {
    return ReadStatus::kTooLarge;
  }

  ScopedGdiplus gdiplus;
  if (!gdiplus.is_initialized()) return ReadStatus::kError;

  std::unique_ptr<Gdiplus::Bitmap> bitmap(
      Gdiplus::Bitmap::FromHBITMAP(hbitmap, nullptr));
  return EncodeGdiplusBitmapToPng(bitmap.get(), out_png);
}

ReadStatus ReadImageFileFromDropList(std::vector<uint8_t>* out_bytes,
                                     std::string* out_file_name) {
  if (!::IsClipboardFormatAvailable(CF_HDROP)) {
    return ReadStatus::kNotFound;
  }
  HDROP hdrop = static_cast<HDROP>(::GetClipboardData(CF_HDROP));
  std::wstring image_path;
  if (!FindFirstImageInDropList(hdrop, &image_path)) {
    return ReadStatus::kNotFound;
  }

  ScopedFileHandle file(::CreateFileW(
      image_path.c_str(), GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
  if (!file.is_valid()) {
    return ReadStatus::kError;
  }

  LARGE_INTEGER file_size{};
  if (::GetFileSizeEx(file.get(), &file_size) == FALSE ||
      file_size.QuadPart <= 0) {
    return ReadStatus::kError;
  }
  if (static_cast<uint64_t>(file_size.QuadPart) > kMaxOutputImageBytes) {
    return ReadStatus::kTooLarge;
  }

  const size_t size = static_cast<size_t>(file_size.QuadPart);
  std::vector<uint8_t> buffer(size);
  size_t total_read = 0;
  while (total_read < size) {
    const DWORD chunk = static_cast<DWORD>(
        (std::min)(size - total_read, static_cast<size_t>(1 << 20)));
    DWORD read_now = 0;
    if (::ReadFile(file.get(), buffer.data() + total_read, chunk, &read_now,
                   nullptr) == FALSE ||
        read_now == 0) {
      return ReadStatus::kError;
    }
    total_read += read_now;
  }

  *out_bytes = std::move(buffer);
  *out_file_name = WideToUtf8(ExtractFileName(image_path));
  return ReadStatus::kOk;
}

bool CheckClipboardHasImage() {
  for (UINT fmt : {GetPngClipboardFormat(), GetMimePngClipboardFormat(),
                   GetJfifClipboardFormat(), GetMimeJpegClipboardFormat()}) {
    if (fmt != 0 && ::IsClipboardFormatAvailable(fmt)) {
      return true;
    }
  }
  if (::IsClipboardFormatAvailable(CF_DIBV5) ||
      ::IsClipboardFormatAvailable(CF_DIB) ||
      ::IsClipboardFormatAvailable(CF_BITMAP)) {
    return true;
  }
  if (::IsClipboardFormatAvailable(CF_HDROP)) {
    ScopedClipboardOpen clip;
    if (!clip.is_open()) return false;
    HDROP hdrop = static_cast<HDROP>(::GetClipboardData(CF_HDROP));
    return FindFirstImageInDropList(hdrop, nullptr);
  }
  return false;
}

ClipboardImageResult ReadImageFromClipboard() {
  ClipboardImageResult res;
  ScopedClipboardOpen clip;
  if (!clip.is_open()) {
    res.status = ReadStatus::kClipboardBusy;
    res.error_message =
        "El portapapeles está ocupado por otra aplicación. Intenta pegar de nuevo.";
    return res;
  }

  // 1. PNG / JPEG encoded stream (Snipping Tool, browsers, Teams, Electron).
  for (UINT fmt : {GetPngClipboardFormat(), GetMimePngClipboardFormat()}) {
    const ReadStatus st = ReadEncodedStreamFromClipboard(fmt, &res.bytes);
    if (st == ReadStatus::kOk) {
      res.status = ReadStatus::kOk;
      return res;
    }
    if (st == ReadStatus::kTooLarge) {
      res.status = ReadStatus::kTooLarge;
      res.error_message =
          "La imagen del portapapeles supera el límite máximo permitido (25 MB).";
      return res;
    }
  }

  // 2. DIBV5 / DIB / HBITMAP encoded in memory to PNG via GDI+.
  for (UINT fmt : {static_cast<UINT>(CF_DIBV5), static_cast<UINT>(CF_DIB)}) {
    const ReadStatus st = ReadDibFromClipboard(fmt, &res.bytes);
    if (st == ReadStatus::kOk) {
      res.status = ReadStatus::kOk;
      return res;
    }
    if (st == ReadStatus::kTooLarge) {
      res.status = ReadStatus::kTooLarge;
      res.error_message =
          "La imagen del portapapeles supera el límite máximo permitido (25 MB).";
      return res;
    }
  }

  {
    const ReadStatus st = ReadHBitmapFromClipboard(&res.bytes);
    if (st == ReadStatus::kOk) {
      res.status = ReadStatus::kOk;
      return res;
    }
    if (st == ReadStatus::kTooLarge) {
      res.status = ReadStatus::kTooLarge;
      res.error_message =
          "La imagen del portapapeles supera el límite máximo permitido (25 MB).";
      return res;
    }
  }

  // 2b. JPEG stream fallback (JFIF / image/jpeg) if no PNG/DIB was available.
  for (UINT fmt : {GetJfifClipboardFormat(), GetMimeJpegClipboardFormat()}) {
    const ReadStatus st = ReadEncodedStreamFromClipboard(fmt, &res.bytes);
    if (st == ReadStatus::kOk) {
      res.status = ReadStatus::kOk;
      res.file_name = "captura.jpg";
      return res;
    }
    if (st == ReadStatus::kTooLarge) {
      res.status = ReadStatus::kTooLarge;
      res.error_message =
          "La imagen del portapapeles supera el límite máximo permitido (25 MB).";
      return res;
    }
  }

  // 3. Image file copied from Windows Explorer (CF_HDROP).
  {
    const ReadStatus st =
        ReadImageFileFromDropList(&res.bytes, &res.file_name);
    if (st == ReadStatus::kOk) {
      res.status = ReadStatus::kOk;
      return res;
    }
    if (st == ReadStatus::kTooLarge) {
      res.status = ReadStatus::kTooLarge;
      res.error_message =
          "El archivo de imagen copiado supera el límite máximo permitido (25 MB).";
      return res;
    }
  }

  res.status = ReadStatus::kNotFound;
  return res;
}

}  // namespace

std::unique_ptr<ClipboardImageChannel> ClipboardImageChannel::Register(
    flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  std::unique_ptr<ClipboardImageChannel> instance(
      new ClipboardImageChannel(std::move(channel)));
  auto* raw_ptr = instance.get();
  raw_ptr->channel_->SetMethodCallHandler(
      [raw_ptr](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) { raw_ptr->HandleMethodCall(call, std::move(result)); });
  return instance;
}

ClipboardImageChannel::ClipboardImageChannel(
    std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel)
    : channel_(std::move(channel)) {}

ClipboardImageChannel::~ClipboardImageChannel() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
  }
}

void ClipboardImageChannel::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "hasImage") {
    result->Success(flutter::EncodableValue(CheckClipboardHasImage()));
    return;
  }

  if (method == "readImage") {
    ClipboardImageResult image = ReadImageFromClipboard();
    if (image.status == ReadStatus::kOk && !image.bytes.empty()) {
      flutter::EncodableMap map;
      map[flutter::EncodableValue("bytes")] =
          flutter::EncodableValue(std::move(image.bytes));
      map[flutter::EncodableValue("fileName")] =
          flutter::EncodableValue(std::move(image.file_name));
      result->Success(flutter::EncodableValue(std::move(map)));
      return;
    }
    if (image.status == ReadStatus::kTooLarge) {
      result->Error("IMAGE_TOO_LARGE", image.error_message);
      return;
    }
    if (image.status == ReadStatus::kClipboardBusy) {
      result->Error("CLIPBOARD_BUSY", image.error_message);
      return;
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  result->NotImplemented();
}
