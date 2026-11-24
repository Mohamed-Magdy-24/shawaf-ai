import 'dart:js_interop';

@JS('eval')
external JSAny? _eval(JSString code);

/// Short two-tone beep through the Web Audio API. Browsers only allow sound after the
/// user has clicked or typed on the page at least once; before that this is silent.
void playAlertSound() {
  try {
    _eval('''(function(){var C=window.AudioContext||window.webkitAudioContext;if(!C)return;
var c=new C();var t=c.currentTime;[880,660].forEach(function(f,i){var o=c.createOscillator();
var g=c.createGain();o.type='sine';o.frequency.value=f;g.gain.value=0.18;o.connect(g);
g.connect(c.destination);o.start(t+i*0.22);o.stop(t+i*0.22+0.18);});
setTimeout(function(){c.close()},900);})()'''
        .toJS);
  } catch (_) {}
}
