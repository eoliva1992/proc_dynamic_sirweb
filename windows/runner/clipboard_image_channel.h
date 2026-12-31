#ifndef RUNNER_CLIPBOARD_IMAGE_CHANNEL_H_
#define RUNNER_CLIPBOARD_IMAGE_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

// Native Win32 MethodChannel ("sirweb/clipboard_image") for inspecting and
// reading clipboard images without spawning PowerShell or creating temp files.
class ClipboardImageChannel {
 public:
  static std::unique_ptr<ClipboardImageChannel> Register(
      flutter::BinaryMessenger* messenger);

  ~ClipboardImageChannel();

  ClipboardImageChannel(const ClipboardImageChannel&) = delete;
  ClipboardImageChannel& operator=(const ClipboardImageChannel&) = delete;

 private:
  explicit ClipboardImageChannel(
      std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel);

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_CLIPBOARD_IMAGE_CHANNEL_H_
