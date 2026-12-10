// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
// Hand-maintained mobile design tokens. scripts/check-mobile-tokens.py compares them with tokens.json.

import SwiftUI

public struct RFTheme: Sendable {
    public let accent: Color
    public let agent_av: Color
    public let avatar_person: Color
    public let badge: Color
    public let bg: Color
    public let bubble_max: CGFloat
    public let chart_1: Color
    public let chart_2: Color
    public let chart_3: Color
    public let chart_4: Color
    public let chart_5: Color
    public let chart_6: Color
    public let column_max: CGFloat
    public let composer_min: CGFloat
    public let control: Color
    public let danger: Color
    public let danger_bg: Color
    public let focus: Color
    public let font: String
    public let font_latin: String
    public let font_mono: String
    public let font_serif: String
    public let gap: CGFloat
    public let incoming: Color
    public let incoming_meta: Color
    public let incoming_quote: Color
    public let input: Color
    public let input_border: Color
    public let line: Color
    public let line_nav: Color
    public let line_soft: Color
    public let line_strong: Color
    public let menu_item_height: CGFloat
    public let mobile_bubble_max: CGFloat
    public let nav: Color
    public let on_accent: Color
    public let on_agent_av: Color
    public let on_avatar_person: Color
    public let on_badge: Color
    public let on_danger: Color
    public let on_primary: Color
    public let on_success: Color
    public let on_tooltip: Color
    public let outgoing: Color
    public let outgoing_meta: Color
    public let outgoing_quote: Color
    public let outgoing_text: Color
    public let overlay: Color
    public let overlay_border: Color
    public let primary: Color
    public let radius_bubble: CGFloat
    public let radius_bubble_joined: CGFloat
    public let radius_button: CGFloat
    public let radius_card: CGFloat
    public let radius_chip: CGFloat
    public let radius_dialog: CGFloat
    public let radius_full: CGFloat
    public let radius_input: CGFloat
    public let radius_lg: CGFloat
    public let radius_md: CGFloat
    public let radius_menu: CGFloat
    public let radius_sheet: CGFloat
    public let radius_sm: CGFloat
    public let radius_xl: CGFloat
    public let radius_xs: CGFloat
    public let rail: Color
    public let rail_active: Color
    public let row_conversation: CGFloat
    public let scrim: Color
    public let secondary: Color
    public let selected: Color
    public let shadow: Color
    public let size_body: CGFloat
    public let size_button: CGFloat
    public let size_caption: CGFloat
    public let size_meta: CGFloat
    public let size_metric: CGFloat
    public let size_mobile_body: CGFloat
    public let size_mobile_caption: CGFloat
    public let size_mobile_large_title: CGFloat
    public let size_page: CGFloat
    public let size_secondary: CGFloat
    public let size_subheading: CGFloat
    public let size_title: CGFloat
    public let success: Color
    public let success_bg: Color
    public let surface: Color
    public let surface_white: Color
    public let text: Color
    public let tooltip: Color
    public let warning: Color
    public let warning_bg: Color
}
public enum RFDesign {
    public static let light = RFTheme(
        accent: Color(.sRGB, red: 0.086274509804, green: 0.086274509804, blue: 0.086274509804, opacity: 1.000000000000),
        agent_av: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.141176470588, opacity: 1.000000000000),
        avatar_person: Color(.sRGB, red: 0.905882352941, green: 0.905882352941, blue: 0.905882352941, opacity: 1.000000000000),
        badge: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.141176470588, opacity: 1.000000000000),
        bg: Color(.sRGB, red: 0.988235294118, green: 0.984313725490, blue: 0.976470588235, opacity: 1.000000000000),
        bubble_max: 600.0,
        chart_1: Color(.sRGB, red: 0.164705882353, green: 0.470588235294, blue: 0.839215686275, opacity: 1.000000000000),
        chart_2: Color(.sRGB, red: 0.921568627451, green: 0.407843137255, blue: 0.203921568627, opacity: 1.000000000000),
        chart_3: Color(.sRGB, red: 0.117647058824, green: 0.541176470588, blue: 0.352941176471, opacity: 1.000000000000),
        chart_4: Color(.sRGB, red: 0.556862745098, green: 0.266666666667, blue: 0.788235294118, opacity: 1.000000000000),
        chart_5: Color(.sRGB, red: 0.760784313725, green: 0.094117647059, blue: 0.356862745098, opacity: 1.000000000000),
        chart_6: Color(.sRGB, red: 0.541176470588, green: 0.427450980392, blue: 0.000000000000, opacity: 1.000000000000),
        column_max: 880.0,
        composer_min: 48.0,
        control: Color(.sRGB, red: 0.556862745098, green: 0.556862745098, blue: 0.556862745098, opacity: 1.000000000000),
        danger: Color(.sRGB, red: 0.776470588235, green: 0.156862745098, blue: 0.156862745098, opacity: 1.000000000000),
        danger_bg: Color(.sRGB, red: 0.988235294118, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        focus: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.141176470588, opacity: 1.000000000000),
        font: "Noto Sans SC",
        font_latin: "Hanken Grotesk",
        font_mono: "JetBrains Mono",
        font_serif: "Hanken Grotesk",
        gap: 16.0,
        incoming: Color(.sRGB, red: 0.937254901961, green: 0.937254901961, blue: 0.937254901961, opacity: 1.000000000000),
        incoming_meta: Color(.sRGB, red: 0.360784313725, green: 0.360784313725, blue: 0.360784313725, opacity: 1.000000000000),
        incoming_quote: Color(.sRGB, red: 0.890196078431, green: 0.890196078431, blue: 0.890196078431, opacity: 1.000000000000),
        input: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        input_border: Color(.sRGB, red: 0.878431372549, green: 0.878431372549, blue: 0.878431372549, opacity: 1.000000000000),
        line: Color(.sRGB, red: 0.901960784314, green: 0.901960784314, blue: 0.901960784314, opacity: 1.000000000000),
        line_nav: Color(.sRGB, red: 0.886274509804, green: 0.886274509804, blue: 0.882352941176, opacity: 1.000000000000),
        line_soft: Color(.sRGB, red: 0.937254901961, green: 0.937254901961, blue: 0.937254901961, opacity: 1.000000000000),
        line_strong: Color(.sRGB, red: 0.831372549020, green: 0.831372549020, blue: 0.831372549020, opacity: 1.000000000000),
        menu_item_height: 38.0,
        mobile_bubble_max: 300.0,
        nav: Color(.sRGB, red: 0.960784313725, green: 0.956862745098, blue: 0.945098039216, opacity: 1.000000000000),
        on_accent: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        on_agent_av: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        on_avatar_person: Color(.sRGB, red: 0.086274509804, green: 0.086274509804, blue: 0.086274509804, opacity: 1.000000000000),
        on_badge: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        on_danger: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        on_primary: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        on_success: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        on_tooltip: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        outgoing: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.141176470588, opacity: 1.000000000000),
        outgoing_meta: Color(.sRGB, red: 0.670588235294, green: 0.670588235294, blue: 0.670588235294, opacity: 1.000000000000),
        outgoing_quote: Color(.sRGB, red: 0.203921568627, green: 0.203921568627, blue: 0.211764705882, opacity: 1.000000000000),
        outgoing_text: Color(.sRGB, red: 0.964705882353, green: 0.964705882353, blue: 0.964705882353, opacity: 1.000000000000),
        overlay: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        overlay_border: Color(.sRGB, red: 0.886274509804, green: 0.886274509804, blue: 0.886274509804, opacity: 1.000000000000),
        primary: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.141176470588, opacity: 1.000000000000),
        radius_bubble: 12.0,
        radius_bubble_joined: 4.0,
        radius_button: 4.0,
        radius_card: 8.0,
        radius_chip: 4.0,
        radius_dialog: 12.0,
        radius_full: 999.0,
        radius_input: 4.0,
        radius_lg: 12.0,
        radius_md: 8.0,
        radius_menu: 12.0,
        radius_sheet: 12.0,
        radius_sm: 6.0,
        radius_xl: 16.0,
        radius_xs: 4.0,
        rail: Color(.sRGB, red: 0.929411764706, green: 0.925490196078, blue: 0.909803921569, opacity: 1.000000000000),
        rail_active: Color(.sRGB, red: 0.886274509804, green: 0.882352941176, blue: 0.870588235294, opacity: 1.000000000000),
        row_conversation: 64.0,
        scrim: Color(.sRGB, red: 0.000000000000, green: 0.000000000000, blue: 0.000000000000, opacity: 0.301960784314),
        secondary: Color(.sRGB, red: 0.345098039216, green: 0.345098039216, blue: 0.345098039216, opacity: 1.000000000000),
        selected: Color(.sRGB, red: 0.901960784314, green: 0.898039215686, blue: 0.886274509804, opacity: 1.000000000000),
        shadow: Color(.sRGB, red: 0.000000000000, green: 0.000000000000, blue: 0.000000000000, opacity: 0.121568627451),
        size_body: 15.0,
        size_button: 14.0,
        size_caption: 11.0,
        size_meta: 12.0,
        size_metric: 32.0,
        size_mobile_body: 17.0,
        size_mobile_caption: 11.0,
        size_mobile_large_title: 32.0,
        size_page: 24.0,
        size_secondary: 13.0,
        size_subheading: 17.0,
        size_title: 20.0,
        success: Color(.sRGB, red: 0.180392156863, green: 0.490196078431, blue: 0.196078431373, opacity: 1.000000000000),
        success_bg: Color(.sRGB, red: 0.909803921569, green: 0.949019607843, blue: 0.913725490196, opacity: 1.000000000000),
        surface: Color(.sRGB, red: 0.937254901961, green: 0.937254901961, blue: 0.937254901961, opacity: 1.000000000000),
        surface_white: Color(.sRGB, red: 1.000000000000, green: 1.000000000000, blue: 1.000000000000, opacity: 1.000000000000),
        text: Color(.sRGB, red: 0.086274509804, green: 0.086274509804, blue: 0.086274509804, opacity: 1.000000000000),
        tooltip: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.141176470588, opacity: 1.000000000000),
        warning: Color(.sRGB, red: 0.603921568627, green: 0.345098039216, blue: 0.000000000000, opacity: 1.000000000000),
        warning_bg: Color(.sRGB, red: 0.984313725490, green: 0.941176470588, blue: 0.870588235294, opacity: 1.000000000000)
    )
    public static let dark = RFTheme(
        accent: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        agent_av: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        avatar_person: Color(.sRGB, red: 0.164705882353, green: 0.164705882353, blue: 0.164705882353, opacity: 1.000000000000),
        badge: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        bg: Color(.sRGB, red: 0.090196078431, green: 0.090196078431, blue: 0.086274509804, opacity: 1.000000000000),
        bubble_max: 600.0,
        chart_1: Color(.sRGB, red: 0.223529411765, green: 0.529411764706, blue: 0.898039215686, opacity: 1.000000000000),
        chart_2: Color(.sRGB, red: 0.850980392157, green: 0.349019607843, blue: 0.149019607843, opacity: 1.000000000000),
        chart_3: Color(.sRGB, red: 0.247058823529, green: 0.709803921569, blue: 0.478431372549, opacity: 1.000000000000),
        chart_4: Color(.sRGB, red: 0.662745098039, green: 0.454901960784, blue: 0.878431372549, opacity: 1.000000000000),
        chart_5: Color(.sRGB, red: 0.898039215686, green: 0.376470588235, blue: 0.603921568627, opacity: 1.000000000000),
        chart_6: Color(.sRGB, red: 0.788235294118, green: 0.635294117647, blue: 0.152941176471, opacity: 1.000000000000),
        column_max: 880.0,
        composer_min: 48.0,
        control: Color(.sRGB, red: 0.478431372549, green: 0.478431372549, blue: 0.478431372549, opacity: 1.000000000000),
        danger: Color(.sRGB, red: 1.000000000000, green: 0.419607843137, blue: 0.419607843137, opacity: 1.000000000000),
        danger_bg: Color(.sRGB, red: 0.180392156863, green: 0.094117647059, blue: 0.094117647059, opacity: 1.000000000000),
        focus: Color(.sRGB, red: 0.784313725490, green: 0.784313725490, blue: 0.784313725490, opacity: 1.000000000000),
        font: "Noto Sans SC",
        font_latin: "Hanken Grotesk",
        font_mono: "JetBrains Mono",
        font_serif: "Hanken Grotesk",
        gap: 16.0,
        incoming: Color(.sRGB, red: 0.141176470588, green: 0.141176470588, blue: 0.141176470588, opacity: 1.000000000000),
        incoming_meta: Color(.sRGB, red: 0.635294117647, green: 0.635294117647, blue: 0.635294117647, opacity: 1.000000000000),
        incoming_quote: Color(.sRGB, red: 0.180392156863, green: 0.180392156863, blue: 0.180392156863, opacity: 1.000000000000),
        input: Color(.sRGB, red: 0.109803921569, green: 0.109803921569, blue: 0.109803921569, opacity: 1.000000000000),
        input_border: Color(.sRGB, red: 0.172549019608, green: 0.172549019608, blue: 0.172549019608, opacity: 1.000000000000),
        line: Color(.sRGB, red: 0.149019607843, green: 0.149019607843, blue: 0.149019607843, opacity: 1.000000000000),
        line_nav: Color(.sRGB, red: 0.117647058824, green: 0.117647058824, blue: 0.117647058824, opacity: 1.000000000000),
        line_soft: Color(.sRGB, red: 0.117647058824, green: 0.117647058824, blue: 0.117647058824, opacity: 1.000000000000),
        line_strong: Color(.sRGB, red: 0.227450980392, green: 0.227450980392, blue: 0.227450980392, opacity: 1.000000000000),
        menu_item_height: 38.0,
        mobile_bubble_max: 300.0,
        nav: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_accent: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_agent_av: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_avatar_person: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        on_badge: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_danger: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_primary: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_success: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        on_tooltip: Color(.sRGB, red: 0.070588235294, green: 0.070588235294, blue: 0.066666666667, opacity: 1.000000000000),
        outgoing: Color(.sRGB, red: 0.227450980392, green: 0.227450980392, blue: 0.235294117647, opacity: 1.000000000000),
        outgoing_meta: Color(.sRGB, red: 0.768627450980, green: 0.768627450980, blue: 0.768627450980, opacity: 1.000000000000),
        outgoing_quote: Color(.sRGB, red: 0.290196078431, green: 0.290196078431, blue: 0.298039215686, opacity: 1.000000000000),
        outgoing_text: Color(.sRGB, red: 0.968627450980, green: 0.968627450980, blue: 0.968627450980, opacity: 1.000000000000),
        overlay: Color(.sRGB, red: 0.117647058824, green: 0.117647058824, blue: 0.117647058824, opacity: 1.000000000000),
        overlay_border: Color(.sRGB, red: 0.188235294118, green: 0.188235294118, blue: 0.188235294118, opacity: 1.000000000000),
        primary: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        radius_bubble: 12.0,
        radius_bubble_joined: 4.0,
        radius_button: 4.0,
        radius_card: 8.0,
        radius_chip: 4.0,
        radius_dialog: 12.0,
        radius_full: 999.0,
        radius_input: 4.0,
        radius_lg: 12.0,
        radius_md: 8.0,
        radius_menu: 12.0,
        radius_sheet: 12.0,
        radius_sm: 6.0,
        radius_xl: 16.0,
        radius_xs: 4.0,
        rail: Color(.sRGB, red: 0.050980392157, green: 0.050980392157, blue: 0.047058823529, opacity: 1.000000000000),
        rail_active: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.129411764706, opacity: 1.000000000000),
        row_conversation: 64.0,
        scrim: Color(.sRGB, red: 0.000000000000, green: 0.000000000000, blue: 0.000000000000, opacity: 0.549019607843),
        secondary: Color(.sRGB, red: 0.619607843137, green: 0.619607843137, blue: 0.619607843137, opacity: 1.000000000000),
        selected: Color(.sRGB, red: 0.133333333333, green: 0.133333333333, blue: 0.129411764706, opacity: 1.000000000000),
        shadow: Color(.sRGB, red: 0.000000000000, green: 0.000000000000, blue: 0.000000000000, opacity: 0.478431372549),
        size_body: 15.0,
        size_button: 14.0,
        size_caption: 11.0,
        size_meta: 12.0,
        size_metric: 32.0,
        size_mobile_body: 17.0,
        size_mobile_caption: 11.0,
        size_mobile_large_title: 32.0,
        size_page: 24.0,
        size_secondary: 13.0,
        size_subheading: 17.0,
        size_title: 20.0,
        success: Color(.sRGB, red: 0.372549019608, green: 0.823529411765, blue: 0.478431372549, opacity: 1.000000000000),
        success_bg: Color(.sRGB, red: 0.078431372549, green: 0.145098039216, blue: 0.101960784314, opacity: 1.000000000000),
        surface: Color(.sRGB, red: 0.129411764706, green: 0.129411764706, blue: 0.129411764706, opacity: 1.000000000000),
        surface_white: Color(.sRGB, red: 0.117647058824, green: 0.117647058824, blue: 0.117647058824, opacity: 1.000000000000),
        text: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        tooltip: Color(.sRGB, red: 0.921568627451, green: 0.921568627451, blue: 0.921568627451, opacity: 1.000000000000),
        warning: Color(.sRGB, red: 0.949019607843, green: 0.725490196078, blue: 0.294117647059, opacity: 1.000000000000),
        warning_bg: Color(.sRGB, red: 0.168627450980, green: 0.133333333333, blue: 0.062745098039, opacity: 1.000000000000)
    )
}
