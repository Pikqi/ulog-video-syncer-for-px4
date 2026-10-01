const std = @import("std");
const c = @import("c.zig").bindings;
const Ui = @This();

show_demo: bool = false,
clicks: u32 = 0,
slider: f32 = 0.5,

/// Returns true when the user requests application shutdown.
pub fn draw(self: *Ui) bool {
    var quit = false;
    c.ImGui_SetNextWindowPos(.{ .x = 24, .y = 24 }, c.ImGuiCond_FirstUseEver);
    c.ImGui_SetNextWindowSize(.{ .x = 420, .y = 260 }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Ulog Syncer", null, 0)) {
        c.ImGui_TextUnformatted("Ulog Syncer - Milestone 1");
        c.ImGui_TextUnformatted("GLFW + OpenGL + Dear ImGui");
        c.ImGui_Separator();
        if (c.ImGui_Button("Click me")) self.clicks +|= 1;
        var buffer: [64]u8 = undefined;
        const label = std.fmt.bufPrintZ(&buffer, "Clicks: {d}", .{self.clicks}) catch unreachable;
        c.ImGui_SameLine();
        c.ImGui_TextUnformatted(label);
        _ = c.ImGui_SliderFloat("Test slider", &self.slider, 0, 1);
        _ = c.ImGui_Checkbox("Show ImGui demo", &self.show_demo);
        c.ImGui_Separator();
        quit = c.ImGui_Button("Quit");
    }
    c.ImGui_End();
    if (self.show_demo) c.ImGui_ShowDemoWindow(&self.show_demo);
    return quit;
}
