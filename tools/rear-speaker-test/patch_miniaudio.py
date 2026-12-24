"""miniaudio asks for the default microphone stream, which Windows runs through
echo cancellation and noise suppression. Those are built to remove what this
program listens for, so ask for the raw stream. It also drops the time stamp
Windows puts on every packet of mic sound, which this program measures by, so
keep it. Usage: patch_miniaudio.py IN OUT"""
import sys

source = open(sys.argv[1], encoding="utf-8").read()
anchor = "    /* Try enabling hardware offloading. */\n"
assert source.count(anchor) == 1
source = source.replace(anchor, """    /* Glass rear-speaker test: no echo cancellation or noise suppression on the mic. */
    if (deviceType == ma_device_type_capture) {
        hr = ma_glass_want_raw ? ma_IAudioClient_QueryInterface(pData->pAudioClient, &MA_IID_IAudioClient2, (void**)&pAudioClient2) : E_NOTIMPL;
        if (SUCCEEDED(hr)) {
            ma_AudioClientProperties raw;
            MA_ZERO_OBJECT(&raw);
            raw.cbSize = sizeof(raw);
            raw.eCategory = MA_AudioCategory_Other;
            raw.Options = MA_AUDCLNT_STREAMOPTIONS_RAW;
            hr = ma_IAudioClient2_SetClientProperties(pAudioClient2, &raw);
            pAudioClient2->lpVtbl->Release(pAudioClient2);
        }
        ma_glass_raw_capture = SUCCEEDED(hr) ? 1 : -1;
        ma_glass_captured = ma_glass_stamp_frame = ma_glass_stamp_time = 0;
    }

""" + anchor)
anchor = """
            hr = ma_IAudioCaptureClient_GetBuffer((ma_IAudioCaptureClient*)pDevice->wasapi.pCaptureClient, (BYTE**)&pDevice->wasapi.pMappedBufferCapture, &pDevice->wasapi.mappedBufferCaptureCap, &flags, NULL, NULL);
            if (hr == S_OK) {
"""
assert source.count(anchor) == 1
source = source.replace(anchor, """
            ma_uint64 glassPosition = 0, glassTime = 0;
            hr = ma_IAudioCaptureClient_GetBuffer((ma_IAudioCaptureClient*)pDevice->wasapi.pCaptureClient, (BYTE**)&pDevice->wasapi.pMappedBufferCapture, &pDevice->wasapi.mappedBufferCaptureCap, &flags, &glassPosition, &glassTime);
            if (hr == S_OK) {
                /* When this packet's first frame was recorded, in 100 ns units, and
                   how many frames came before it. 4 is "the time stamp is wrong". */
                if ((flags & 4) == 0 && glassTime != 0) {
                    ma_glass_stamp_frame = ma_glass_captured;
                    ma_glass_stamp_time = glassTime;
                }
                ma_glass_captured += pDevice->wasapi.mappedBufferCaptureCap;
""")
anchor = "#define MA_VERSION_MAJOR"
assert source.count(anchor) == 1
source = source.replace(anchor, "#define MA_GLASS_RAW_CAPTURE\nstatic int ma_glass_raw_capture = 0, ma_glass_want_raw = 1;\n"
                        "static unsigned long long ma_glass_captured = 0, ma_glass_stamp_frame = 0, ma_glass_stamp_time = 0;\n" + anchor)
open(sys.argv[2], "w", encoding="utf-8").write(source)
