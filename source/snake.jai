#run {
#if OS == .WINDOWS {
        WR :: #import "Windows_Resources";
        WR.disable_runtime_console();
    }
}

my_window: Window_Type;
working_directory_set := false;

GRID_WIDTH       :: 20;
MAX_SNAKE_LENGTH :: GRID_WIDTH * GRID_WIDTH;
CANVAS_SIZE      :: GRID_WIDTH * 32; // Initial board size.
SCORE_ROWS       :: 2; // Height of the score strip above the board, in cells.

// Board layout in pixels, recomputed by update_layout() when the window is resized.
cell_size:    float;
board_size:   float;
board_origin: Vector2;

snake: [MAX_SNAKE_LENGTH]Vector2;
snake_count: int; // Number of segments, including head and tail.
snake_head_pos: Vector2;
food_pos: Vector2;
move_direction: Vector2; // Direction of the last move made.
next_direction: Vector2; // Direction requested by the player, applied on the next tick.
Game_State :: enum { MENU; PLAYING; PAUSED; GAME_OVER; WON; }
state: Game_State; // Starts as .MENU, the first value.
menu_selected: int;
quit: bool;
score: int;
high_score: int;
HIGH_SCORE_FILE :: "highscore.txt"; // Stored next to the executable.
TICK_RATE     : float64 : 0.09;  // Seconds between moves at the start of a game.
TICK_SPEEDUP  : float64 : 0.001; // How much faster each food makes the snake.
MIN_TICK_RATE : float64 : 0.05;
tick_timer: float64 = TICK_RATE;    // Time left until the next move.
tick_duration: float64 = TICK_RATE; // Total length of the current move.
previous_tail_pos: Vector2;         // Where the tail was before the last move, for smooth drawing.

next_frame_time: float64; // When the next frame should start, see wait_for_next_frame().
data_folder: string;
Texture :: Simp.Texture;

Textures :: struct {
    head_map: Texture;
    body_map: Texture;
    tail_map: Texture;
    food_map: Texture;
}

main :: () {
#if OS == .WINDOWS {
        Windows :: #import "Windows";
        Windows.SetProcessDPIAware();
        Windows.timeBeginPeriod(1);
    }

    my_window = create_window(CANVAS_SIZE, CANVAS_SIZE + SCORE_ROWS * 32, "Snake");
    Simp.set_render_target(my_window, .LEFT_HANDED);
    init_frame_pacing();
    update_layout();

    data_folder = join(path_strip_filename(get_path_of_running_executable()), "textures");
    print("data_folder is '%'\n", data_folder);

    textures: Textures;
    init_textures(*textures);
    my_init_fonts();
    random_seed(current_time_consensus().low);
    load_high_score();

    last_time := seconds_since_init();
    while !quit {
        Input.update_window_events();
        for Input.get_window_resizes() {
            if it.window == my_window {
                Simp.update_window(my_window);
                update_layout();
            }
        }

        for Input.events_this_frame {
            if it.type == .QUIT then quit = true;

            if it.type == .KEYBOARD && it.key_pressed && !it.repeat  handle_key(it.key_code);
        }

        now := seconds_since_init();
        dt  := now - last_time;
        last_time = now;

        if state == .PLAYING  update_game(dt);
        draw_game(*textures);
        wait_for_next_frame();
        reset_temporary_storage();
    }

    save_high_score();
}

// On macOS, OpenGL's own vsync blocks for irregular amounts of time, which makes motion uneven. The system
// composites windows, so they don't tear without it. We turn it off and match the display's refresh rate ourselves.
// On other platforms the driver's vsync is normally on, and we only cap the frame rate in case it isn't.
init_frame_pacing :: () {
    #if OS == .MACOS {
        interval: s32 = 0;
        gl_context := AppKit.NSOpenGLContext.currentContext();
        AppKit.NSOpenGLContext.setValues(gl_context, *interval, .NSOpenGLContextParameterSwapInterval);
    }
    next_frame_time = seconds_since_init();
}

get_target_fps :: () -> float64 {
    #if OS == .MACOS {
        // The window can move between displays, so this is looked up every frame.
        get_object :: #type (*void, ObjC.Selector) -> *void #c_call;
        get_int    :: #type (*void, ObjC.Selector) -> s64 #c_call;

        screen := (cast(get_object) ObjC.objc_msgSend)(my_window, ObjC.selector("screen"));
        if screen { // Null when the window is off screen.
            fps := (cast(get_int) ObjC.objc_msgSend)(screen, ObjC.selector("maximumFramesPerSecond")); // Needs macOS 12.
            if fps > 0  return xx fps;
        }
        return 60;
    } else {
        return 240;
    }
}

wait_for_next_frame :: () {
    now := seconds_since_init();
    next_frame_time = max(next_frame_time + 1 / get_target_fps(), now); // Don't try to catch up after a slow frame.

    // Sleeping isn't precise, so stop a little early and spin for the rest.
    SPIN_TIME :: 0.002;
    while next_frame_time - seconds_since_init() > SPIN_TIME  sleep_milliseconds(1);
    while seconds_since_init() < next_frame_time {}
}

// Fit the largest possible square board, plus the score strip above it, into the window and center them.
update_layout :: () {
    width, height := Simp.get_render_dimensions(my_window);

    // Whole-pixel cells, so there are no seams between segments.
    cell_pixels := max(min(width / GRID_WIDTH, height / (GRID_WIDTH + SCORE_ROWS)), 1);
    board_pixels := cell_pixels * GRID_WIDTH;
    strip_pixels := cell_pixels * SCORE_ROWS;

    cell_size    = xx cell_pixels;
    board_size   = xx board_pixels;
    board_origin = .{xx ((width - board_pixels) / 2), xx ((height - board_pixels - strip_pixels) / 2 + strip_pixels)};
}

// Moves happen at a fixed rate that doesn't depend on the frame rate. draw_snake fills in the motion between them.
update_game :: (dt: float64) {
    // Clamp dt so a long stall doesn't cause a burst of moves afterwards.
    tick_timer -= min(dt, 0.1);

    // Leftover time carries over to the next move, so the average speed is exact.
    while tick_timer <= 0 && state == .PLAYING {
        tick_duration = max(TICK_RATE - score * TICK_SPEEDUP, MIN_TICK_RATE);
        tick_timer   += tick_duration;
        move_snake();
    }
}

move_snake :: () {
    wrap :: x => xx (x + GRID_WIDTH) % GRID_WIDTH;

    move_direction = next_direction;

    next_part_pos := snake[0];
    snake[0] += move_direction;
    snake[0].x = xx wrap(snake[0].x);
    snake[0].y = xx wrap(snake[0].y);
    head_pos := snake[0];

    for 1..snake_count-1 {
        cur_pos := snake[it];
        snake[it] = next_part_pos;
        next_part_pos = cur_pos;
    }
    previous_tail_pos = next_part_pos;

    for 1..snake_count-1 {
        if snake[it] == head_pos {
            end_game(.GAME_OVER);
            return;
        }
    }

    if head_pos == food_pos {
        snake[snake_count] = next_part_pos;
        snake_count += 1;
        score += 1;

        if snake_count == MAX_SNAKE_LENGTH {
            end_game(.WON);
        } else {
            get_new_food_pos();
        }
    }
}

draw_game :: (textures: *Textures) {
    // Darker margins, so the board edges are visible when the window isn't square.
    Simp.clear_render_target(.08, .04, .04, 1);
    Simp.set_shader_for_color();
    Simp.immediate_quad(board_origin.x, board_origin.y, board_origin.x + board_size, board_origin.y + board_size, .{.15, .08, .08, 1});

    if state != .MENU {
        draw_snake(*textures.head_map, *textures.body_map, *textures.tail_map);
        if state != .WON  draw_food(*textures.food_map);
    }
    draw_score();
    if state != .PLAYING  draw_menu();

    Simp.swap_buffers(my_window, vsync=true);
}

// The head slides out of snake[1] into snake[0], and the tail slides into its last cell.
// Everything in between stays still, so the snake also looks right in corners.
draw_snake :: (head: *Texture, body: *Texture, tail: *Texture) {
    // How far we are into the current move, from 0 to 1.
    progress := cast(float) clamp(1 - tick_timer / tick_duration, 0, 1);
    if state == .WON  progress = 1;

    // While crossing an edge, sprites stick out of the board. Hide that part.
    x0 := cast(s32) board_origin.x;
    y0 := cast(s32) board_origin.y;
    Simp.set_scissor(x0, y0, x0 + cast(s32) board_size, y0 + cast(s32) board_size);
    defer Simp.clear_scissor();

    last := snake_count - 1;

    Simp.set_shader_for_images(body);
    for 2..last-1  draw_sprite(snake[it], .{1, 0});

    // The part of snake[1] that the head has already left.
    draw_partial_cell(snake[1], move_direction, 0, progress);

    // The tail doesn't move when the snake has just grown.
    tail_direction := wrap_direction(previous_tail_pos, snake[last]);
    tail_offset: Vector2;
    if previous_tail_pos == snake[last] {
        tail_direction = wrap_direction(snake[last], snake[last-1]);
    } else {
        // The part of the last cell that the tail hasn't reached yet.
        draw_partial_cell(snake[last], tail_direction, progress, 1);
        tail_offset = tail_direction * (progress - 1);
    }

    Simp.set_shader_for_images(tail);
    draw_moving_sprite(snake[last], tail_offset, tail_direction);

    Simp.set_shader_for_images(head);
    draw_moving_sprite(snake[0], move_direction * (progress - 1), move_direction);
}

SNAKE_COLOR :: Vector4.{.50, .50, .50, 1};

// Draws a sprite one cell in size, rotated to face direction. The position is in cells.
draw_sprite :: (position: Vector2, direction: Vector2) {
    half   := cell_size / 2;
    center := board_origin + position * cell_size + Vector2.{half, half};

    forward := direction * half;
    side    := Vector2.{-forward.y, forward.x};

    Simp.immediate_quad(center - forward - side, center + forward - side, center + forward + side, center - forward + side, SNAKE_COLOR);
}

// Draws a sprite that is offset from its cell. If that takes it over an edge, it's drawn on the opposite side too.
draw_moving_sprite :: (cell: Vector2, offset: Vector2, direction: Vector2) {
    position := cell + offset;
    draw_sprite(position, direction);

    wrapped := position;
    if position.x < 0             wrapped.x += GRID_WIDTH;
    if position.x > GRID_WIDTH-1  wrapped.x -= GRID_WIDTH;
    if position.y < 0             wrapped.y += GRID_WIDTH;
    if position.y > GRID_WIDTH-1  wrapped.y -= GRID_WIDTH;
    if wrapped != position  draw_sprite(wrapped, direction);
}

// Fills the part of a cell between from and to (0 to 1), measured along direction.
draw_partial_cell :: (cell: Vector2, direction: Vector2, from: float, to: float) {
    half   := cell_size / 2;
    center := board_origin + cell * cell_size + Vector2.{half, half};

    side  := Vector2.{-direction.y, direction.x} * half;
    start := center + direction * ((from - .5) * cell_size);
    end   := center + direction * ((to   - .5) * cell_size);

    Simp.immediate_quad(start - side, end - side, end + side, start + side, SNAKE_COLOR);
}

wrap_direction :: (from: Vector2, to: Vector2) -> Vector2 {
    dx := to.x - from.x;
    dy := to.y - from.y;

    if dx > 1  dx -= GRID_WIDTH;
    if dx < -1 dx += GRID_WIDTH;
    if dy > 1  dy -= GRID_WIDTH;
    if dy < -1 dy += GRID_WIDTH;

    dx = clamp(dx, -1, 1);
    dy = clamp(dy, -1, 1);

    return .{dx, dy};
}

draw_food :: (texture: *Texture) {
    Simp.set_shader_for_images(texture);
    p := board_origin + food_pos * cell_size;
    Simp.immediate_quad(p.x, p.y, p.x + cell_size, p.y + cell_size, .{.1, .90, .90, 1});
}

// Expects at least one free cell on the board.
get_new_food_pos :: () {
    while true {
        food_pos.x = xx (random_get() % GRID_WIDTH);
        food_pos.y = xx (random_get() % GRID_WIDTH);

        on_snake := false;
        for 0..snake_count-1 {
            if snake[it] == food_pos  on_snake = true;
        }
        if !on_snake  return;
    }
}

TEXT_COLOR     :: Vector4.{1, 1, 1, 1};
DIM_TEXT_COLOR :: Vector4.{.65, .6, .6, 1};
SELECTED_COLOR :: Vector4.{1, .8, .2, 1};

Text_Align :: enum { LEFT; CENTER; RIGHT; }

// Draws text aligned horizontally to x, and centered vertically on center_y.
draw_aligned_text :: (font: *Simp.Dynamic_Font, text: string, x: float, center_y: float, align: Text_Align, color: Vector4) {
    width := cast(float) Simp.prepare_text(font, text);

    left := x;
    if align == .CENTER  left -= width / 2;
    if align == .RIGHT   left -= width;

    // Simp positions text by its baseline, which is at the bottom of the capital letters.
    baseline := center_y + font.typical_ascender / 2.0;

    Simp.draw_prepared_text(font, cast(int) left, cast(int) baseline, color);
}

draw_score :: () {
    font     := get_font(TEXT_SIZE);
    margin   := cell_size / 2;
    center_y := board_origin.y - cell_size * SCORE_ROWS / 2;

    draw_aligned_text(font, tprint("Score: %", score), board_origin.x + margin, center_y, .LEFT, TEXT_COLOR);
    draw_aligned_text(font, tprint("Best: %", max(score, high_score)), board_origin.x + board_size - margin, center_y, .RIGHT, DIM_TEXT_COLOR);
}

draw_menu :: () {
    // Dim the board, so the text is readable on top of the snake.
    Simp.set_shader_for_color(enable_blend = true);
    Simp.immediate_quad(board_origin.x, board_origin.y, board_origin.x + board_size, board_origin.y + board_size, .{0, 0, 0, .6});

    title, items := get_menu();

    title_height := cell_size * 3;
    item_height  := cell_size * 1.5;
    menu_height  := title_height + item_height * items.count;

    // Center the whole menu, title included, on the board.
    center_x := board_origin.x + board_size / 2;
    y        := board_origin.y + (board_size - menu_height) / 2;

    draw_aligned_text(get_font(TITLE_SIZE), title, center_x, y + title_height / 2, .CENTER, TEXT_COLOR);
    y += title_height;

    for items {
        color := ifx it_index == menu_selected then SELECTED_COLOR else DIM_TEXT_COLOR;
        draw_aligned_text(get_font(TEXT_SIZE), it, center_x, y + item_height / 2, .CENTER, color);
        y += item_height;
    }
}

// Font heights, in cells.
TEXT_SIZE  :: 0.85;
TITLE_SIZE :: 2.0;

// Simp caches fonts by size, so this only loads when the size changes.
get_font :: (size_in_cells: float) -> *Simp.Dynamic_Font {
    pixel_height := max(cast(int) (cell_size * size_in_cells), 1);
    font := Simp.get_font_at_size("font", "font.ttf", pixel_height);
    assert(font != null);
    return font;
}

my_init_fonts :: () {
    if !working_directory_set {
        path := path_strip_filename(get_path_of_running_executable());
        set_working_directory(path);
        working_directory_set = true;
    }
    get_font(TEXT_SIZE); // Load it now, so a missing font fails at startup.
}

init_game :: () {
    save_high_score(); // In case an unfinished game is being restarted.
    score = 0;
    snake_head_pos = .{GRID_WIDTH/3, GRID_WIDTH/3};
    snake[0] = snake_head_pos;
    snake[1] = snake_head_pos - .{0, 1};
    snake[2] = snake_head_pos - .{0, 2};
    snake_count = 3;
    move_direction = .{0, 1};
    next_direction = move_direction;
    tick_timer = TICK_RATE;
    tick_duration = TICK_RATE;
    previous_tail_pos = snake[2] - .{0, 1};
    state = .PLAYING;
    get_new_food_pos();
}

init_textures :: (textures: *Textures) {
    textures.head_map = make_texture(tprint("head.png"));
    textures.body_map = make_texture(tprint("body.png"));
    textures.tail_map = make_texture(tprint("tail.png"));
    textures.food_map = make_texture(tprint("food.png"));
}

make_texture :: (name: string) -> Texture {
    filename := tprint("%/%", data_folder, name);

    result: Texture;
    success := Simp.texture_load_from_file(*result, filename);

    if !success  log_error("Unable to load texture '%'.\n", filename);
    assert(success);

    return result;
}

get_menu :: () -> title: string, items: [] string {
    if state == {
        case .PAUSED;    return "Paused",     .["Resume", "Restart", "Main Menu"];
        case .GAME_OVER; return "Game Over!", .["Play Again", "Main Menu"];
        case .WON;       return "You won!",   .["Play Again", "Main Menu"];
    }
    return "Snake", .["Start", "Quit"];
}

open_menu :: (new_state: Game_State) {
    state = new_state;
    menu_selected = 0;
}

handle_key :: (key: Input.Key_Code) {
    if state == .PLAYING {
        if key == {
            case .ESCAPE; #through;
            case .F1;          open_menu(.PAUSED);
            // Compare with the last move made, so quick presses can't reverse the snake into itself.
            case .ARROW_UP;    if move_direction != .{0, 1}   next_direction = .{0, -1};
            case .ARROW_DOWN;  if move_direction != .{0, -1}  next_direction = .{0, 1};
            case .ARROW_LEFT;  if move_direction != .{1, 0}   next_direction = .{-1, 0};
            case .ARROW_RIGHT; if move_direction != .{-1, 0}  next_direction = .{1, 0};
        }
        return;
    }

    title, items := get_menu();
    if key == {
        case .ARROW_UP;   menu_selected = (menu_selected + items.count - 1) % items.count;
        case .ARROW_DOWN; menu_selected = (menu_selected + 1) % items.count;
        case .ENTER;      choose(items[menu_selected]);
        case .ESCAPE; #through;
        case .F1;         if state == .PAUSED  state = .PLAYING;
    }
}

choose :: (item: string) {
    if item == {
        case "Resume";    state = .PLAYING;
        case "Main Menu"; save_high_score(); open_menu(.MENU);
        case "Quit";      quit = true;
        case;             init_game(); // Start, Restart and Play Again.
    }
}

end_game :: (new_state: Game_State) {
    save_high_score();
    open_menu(new_state);
}

save_high_score :: () {
    if score <= high_score  return;
    high_score = score;
    if !write_entire_file(HIGH_SCORE_FILE, tprint("%", high_score)) {
        log_error("Unable to save the high score.\n");
    }
}

load_high_score :: () {
    if !file_exists(HIGH_SCORE_FILE)  return;
    text, success := read_entire_file(HIGH_SCORE_FILE);
    if success  high_score = string_to_int(text);
}


#import "Window_Creation";
#import "Basic";
#import "Math";
#import "System";
#import "String";
#import "Random";
#import "File";
#import "File_Utilities";

Simp  :: #import "Simp";
Input :: #import "Input";

#if OS == .MACOS {
    ObjC   :: #import "Objective_C";
    AppKit :: #import "Objective_C/AppKit";
}
