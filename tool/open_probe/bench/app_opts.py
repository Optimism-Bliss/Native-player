# các thiết lập app đang đặt cho mpv (media_kit _create + player_host._create), phần ảnh hưởng mở phim
BASE = {
  'idle': 'yes', 'keep-open': 'yes', 'audio-display': 'no', 'hr-seek': 'yes', 'hr-seek-framedrop': 'no',
  'cache': 'yes', 'cache-on-disk': 'no', 'force-seekable': 'yes', 'network-timeout': '60', 'stream-buffer-size': '4M',
  'demuxer-max-bytes': '256M', 'demuxer-max-back-bytes': '85M', 'cache-pause-wait': '3', 'demuxer-readahead-secs': '60',
  'slang': 'vi,vie,en,eng', 'vo': 'null', 'ao': 'null', 'hwdec': 'no', 'tls-verify': 'no', 'config': 'no', 'osc': 'no', 'load-scripts': 'no', 'ytdl': 'no',
  'sub-auto': 'no', 'terminal': 'no',
  'demuxer-lavf-o': 'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,protocol_whitelist=[udp,rtp,tcp,tls,data,file,http,https,crypto]',
}
