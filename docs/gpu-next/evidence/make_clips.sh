#!/bin/bash
# Synthetic clips: a full-range luma ramp tagged as SDR BT.709 and as HDR10 (BT.2020 / PQ, MaxCLL 1000).
ffmpeg -y -f lavfi -i "gradients=size=1280x720:rate=24:duration=3:speed=0:c0=0x000000:c1=0xffffff:x0=0:y0=0:x1=1280:y1=0:nb_colors=2,format=yuv420p10le" -c:v libx265 -preset ultrafast -x265-params "log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400:hdr10=1:repeat-headers=1" hdr10_ramp.mkv
ffmpeg -y -f lavfi -i "gradients=size=1280x720:rate=24:duration=3:speed=0:c0=0x000000:c1=0xffffff:x0=0:y0=0:x1=1280:y1=0:nb_colors=2,format=yuv420p" -c:v libx264 -preset ultrafast -x264-params "colorprim=bt709:transfer=bt709:colormatrix=bt709" sdr_ramp.mkv
# then: for c in hdr10_ramp sdr_ramp; do for vo in gpu gpu-next; do xvfb-run -a -s "-screen 0 1280x720x24" python3 shot.py $c.mkv $vo ${c}_$vo.png; done; done; python3 cmp.py
