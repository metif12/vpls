module lsp

import modules.analysis { Rgba8 }
import modules.text { Range }
import modules.rpc { Fault }

pub struct ColorInformation {
pub:
	range Range
	color Color
}

pub struct ColorPresentationParams {
	DocumentRangeParams
pub:
	color Color @[required]
}

pub struct ColorPresentation {
pub:
	label     string
	text_edit TextEdit @[json: 'textEdit']
}

pub struct Color {
pub:
	red   f64 @[required]
	green f64 @[required]
	blue  f64 @[required]
	alpha f64 @[required]
}

pub fn Color.from_bytes(value Rgba8) Color {
	mut rgba := [4]f64{}
	for slot, channel in value { rgba[slot] = channel / 255.0 }
	return Color{rgba[0], rgba[1], rgba[2], rgba[3]}
}

pub fn (c Color) bytes() !Rgba8 {
	mut value := Rgba8{}
	for slot, channel in [c.red, c.green, c.blue, c.alpha]! {
		if !(channel >= 0 && channel <= 1) {
			return Fault{.invalid_params, 'color channel outside [0, 1]'}
		}
		value[slot] = u8(channel * 255.0 + 0.5)
	}
	return value
}
