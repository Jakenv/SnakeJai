#run {
#if OS == .WINDOWS {
        WR :: #import "Windows_Resources";
        WR.disable_runtime_console();
    }
}

GRID_WIDTH       :: 20;
MAX_SNAKE_LENGTH :: GRID_WIDTH * GRID_WIDTH;
SCORE_ROWS       :: 2;  // Height of the score strip above the board, in cells.
START_CELL_SIZE  :: 32; // In pixels. After that it follows the window size.

TICK_RATE     : float64 : 0.09;  // Seconds between moves at the start of a game.
TICK_SPEEDUP  : float64 : 0.001; // How much faster each food makes the snake.
MIN_TICK_RATE : float64 : 0.05;

HIGH_SCORE_FILE :: "highscore.txt"; // Stored next to the executable.

TEXT_SIZE      :: 0.85; // Font heights, in cells.
TITLE_SIZE     :: 2.0;
TEXT_COLOR     :: Vector4.{1, 1, 1, 1};
DIM_TEXT_COLOR :: Vector4.{.65, .6, .6, 1};
SELECTED_COLOR :: Vector4.{1, .8, .2, 1};
SNAKE_COLOR    :: Vector4.{.50, .50, .50, 1};
FOOD_COLOR     :: Vector4.{.1, .90, .90, 1};

Game_State :: enum { MENU; PLAYING; PAUSED; GAME_OVER; WON; }

Menu :: struct { title: string; items: [] string; }
MENUS :: Menu.[ // One for each Game_State, in the same order.
    .{"Snake",      .["Start", "Quit"]},
    .{"",           .[]},
    .{"Paused",     .["Resume", "Restart", "Main Menu"]},
    .{"Game Over!", .["Play Again", "Main Menu"]},
    .{"You won!",   .["Play Again", "Main Menu"]},
];

my_window: Window_Type;
cell_size:    float; // Board layout in pixels.
board_size:   float;
board_origin: Vector2;

state: Game_State;
menu_selected: int;
score: int;
high_score: int;

snake: [MAX_SNAKE_LENGTH] Vector2;
snake_count: int;           // Number of segments, including head and tail.
previous_tail_pos: Vector2; // Where the tail was before the last move, for smooth drawing.
move_direction: Vector2;    // Direction of the last move made.
next_direction: Vector2;    // Direction requested by the player, applied on the next move.
food_pos: Vector2;
tick_timer: float64;        // Time left until the next move.
tick_duration: float64;     // Total length of the current move.

main :: () {
    #if OS == .WINDOWS {
        Windows :: #import "Windows";
        Windows.SetProcessDPIAware();
        Windows.timeBeginPeriod(1);
    }

    set_working_directory(path_strip_filename(get_path_of_running_executable()));
    random_seed(current_time_consensus().low);

    my_window = create_window(GRID_WIDTH * START_CELL_SIZE, (GRID_WIDTH + SCORE_ROWS) * START_CELL_SIZE, "Snake");
    Simp.set_render_target(my_window, .LEFT_HANDED);

    // On macOS, OpenGL's own vsync blocks for irregular amounts of time, which makes motion uneven. The system
    // composites windows, so they don't tear without it. We turn it off and match the display's refresh rate ourselves.
    // On other platforms the driver's vsync is normally on, and we only cap the frame rate in case it isn't.
    #if OS == .MACOS {
        swap_interval: s32 = 0;
        AppKit.NSOpenGLContext.setValues(AppKit.NSOpenGLContext.currentContext(), *swap_interval, .NSOpenGLContextParameterSwapInterval);
    }

    head_texture, body_texture, tail_texture, food_texture: Simp.Texture;
    texture_names    := string.["textures/head.png", "textures/body.png", "textures/tail.png", "textures/food.png"];
    texture_pointers := (*Simp.Texture).[*head_texture, *body_texture, *tail_texture, *food_texture];
    for name: texture_names {
        success := Simp.texture_load_from_file(texture_pointers[it_index], name);
        if !success  log_error("Unable to load texture '%'.\n", name);
        assert(success);
    }

    if file_exists(HIGH_SCORE_FILE) {
        text, success := read_entire_file(HIGH_SCORE_FILE);
        if success  high_score = string_to_int(text);
    }

    quit := false;
    last_time := seconds_since_init();
    next_frame_time := last_time;

    while !quit {
        // Layout: fit the largest possible board, plus the score strip above it, into the window and center them.
        Input.update_window_events();
        for Input.get_window_resizes()  if it.window == my_window  Simp.update_window(my_window);

        {
            width, height := Simp.get_render_dimensions(my_window);

            // Whole-pixel cells, so there are no seams between segments.
            cell_pixels  := max(min(width / GRID_WIDTH, height / (GRID_WIDTH + SCORE_ROWS)), 1);
            board_pixels := cell_pixels * GRID_WIDTH;
            strip_pixels := cell_pixels * SCORE_ROWS;

            cell_size    = xx cell_pixels;
            board_size   = xx board_pixels;
            board_origin = .{xx ((width - board_pixels) / 2), xx ((height - board_pixels - strip_pixels) / 2 + strip_pixels)};
        }

        // Input
        for Input.events_this_frame {
            if it.type == .QUIT  quit = true;
            if it.type != .KEYBOARD || !it.key_pressed || it.repeat  continue;

            if state == .PLAYING {
                if it.key_code == {
                    // Compare with the last move made, so quick presses can't reverse the snake into itself.
                    case .ARROW_UP;    if move_direction != .{0, 1}   next_direction = .{0, -1};
                    case .ARROW_DOWN;  if move_direction != .{0, -1}  next_direction = .{0, 1};
                    case .ARROW_LEFT;  if move_direction != .{1, 0}   next_direction = .{-1, 0};
                    case .ARROW_RIGHT; if move_direction != .{-1, 0}  next_direction = .{1, 0};
                    case .ESCAPE; #through;
                    case .F1;          state = .PAUSED; menu_selected = 0;
                }
                continue;
            }

            items := MENUS[cast(int) state].items;
            if it.key_code == {
                case .ARROW_UP;   menu_selected = (menu_selected + items.count - 1) % items.count;
                case .ARROW_DOWN; menu_selected = (menu_selected + 1) % items.count;
                case .ESCAPE; #through;
                case .F1;         if state == .PAUSED  state = .PLAYING;

                case .ENTER;
                    if items[menu_selected] == {
                        case "Resume";    state = .PLAYING;
                        case "Main Menu"; state = .MENU; menu_selected = 0;
                        case "Quit";      quit = true;

                        case; // Start, Restart and Play Again.
                            state = .PLAYING;
                            score = 0;
                            move_direction = .{0, 1};
                            next_direction = move_direction;
                            tick_duration  = TICK_RATE;
                            tick_timer     = TICK_RATE;

                            snake_count = 3;
                            snake[0] = .{GRID_WIDTH/3, GRID_WIDTH/3};
                            snake[1] = snake[0] - move_direction;
                            snake[2] = snake[1] - move_direction;
                            previous_tail_pos = snake[2] - move_direction;
                            place_food();
                    }
            }
        }

        // Update: moves happen at a fixed rate that doesn't depend on the frame rate. Drawing fills in the motion between them.
        now := seconds_since_init();
        if state == .PLAYING  tick_timer -= min(now - last_time, 0.1); // Limited, so a long stall doesn't cause a burst of moves.
        last_time = now;

        while state == .PLAYING && tick_timer <= 0 {
            // Leftover time carries over to the next move, so the average speed is exact.
            tick_duration = max(TICK_RATE - score * TICK_SPEEDUP, MIN_TICK_RATE);
            tick_timer   += tick_duration;

            // Move every segment to where the one in front of it was, then move the head, wrapping around the edges.
            previous_tail_pos = snake[snake_count-1];
            for < 1..snake_count-1  snake[it] = snake[it-1];

            move_direction = next_direction;
            snake[0] += move_direction;
            if snake[0].x < 0            snake[0].x += GRID_WIDTH;
            if snake[0].x >= GRID_WIDTH  snake[0].x -= GRID_WIDTH;
            if snake[0].y < 0            snake[0].y += GRID_WIDTH;
            if snake[0].y >= GRID_WIDTH  snake[0].y -= GRID_WIDTH;

            for 1..snake_count-1  if snake[it] == snake[0] { state = .GAME_OVER; menu_selected = 0; }

            if state == .PLAYING && snake[0] == food_pos {
                snake[snake_count] = previous_tail_pos;
                snake_count += 1;
                score += 1;

                if score > high_score {
                    high_score = score;
                    success := write_entire_file(HIGH_SCORE_FILE, tprint("%", high_score));
                    if !success  log_error("Unable to save the high score.\n");
                }

                if snake_count == MAX_SNAKE_LENGTH { state = .WON; menu_selected = 0; }
                else                               place_food();
            }
        }

        // Draw
        board_end := board_origin + Vector2.{board_size, board_size};

        // Darker margins, so the board edges are visible when the window isn't square.
        Simp.clear_render_target(.08, .04, .04, 1);
        Simp.set_shader_for_color();
        Simp.immediate_quad(board_origin.x, board_origin.y, board_end.x, board_end.y, .{.15, .08, .08, 1});

        if state != .MENU {
            // While crossing an edge, sprites stick out of the board. Hide that part.
            Simp.set_scissor(board_origin, board_end);

            // How far we are into the current move, from 0 to 1.
            progress := cast(float) clamp(1 - tick_timer / tick_duration, 0, 1);
            if state == .WON  progress = 1;

            // The head slides out of snake[1] into snake[0], and the tail slides into its last cell.
            // Everything in between stays still, so the snake also looks right in corners.
            last := snake_count - 1;
            for 2..last-1  draw_sprite(*body_texture, snake[it], .{1, 0});
            draw_sprite(*body_texture, snake[1], move_direction, 0, progress); // The part the head has already left.

            // The tail stays where it is when the snake has just grown.
            tail_moved := previous_tail_pos != snake[last];
            tail_direction := ifx tail_moved then snake[last] - previous_tail_pos else snake[last-1] - snake[last];
            if tail_direction.x >  1  tail_direction.x -= GRID_WIDTH; // These two cells are on opposite edges.
            if tail_direction.x < -1  tail_direction.x += GRID_WIDTH;
            if tail_direction.y >  1  tail_direction.y -= GRID_WIDTH;
            if tail_direction.y < -1  tail_direction.y += GRID_WIDTH;

            if tail_moved {
                draw_sprite(*body_texture, snake[last], tail_direction, progress, 1); // The part the tail hasn't reached yet.
                draw_sprite(*tail_texture, snake[last], tail_direction, progress - 1, progress);
            } else {
                draw_sprite(*tail_texture, snake[last], tail_direction);
            }

            draw_sprite(*head_texture, snake[0], move_direction, progress - 1, progress);
            if state != .WON  draw_sprite(*food_texture, food_pos, .{1, 0}, color = FOOD_COLOR);

            Simp.clear_scissor();
        }

        // Score strip
        strip_y := board_origin.y - cell_size * SCORE_ROWS / 2;
        draw_text(tprint("Score: %", score),     board_origin.x + cell_size / 2, strip_y, 0, TEXT_SIZE, TEXT_COLOR);
        draw_text(tprint("Best: %", high_score), board_end.x - cell_size / 2,    strip_y, 1, TEXT_SIZE, DIM_TEXT_COLOR);

        if state != .PLAYING {
            // Dim the board, so the text is readable on top of the snake.
            Simp.set_shader_for_color(enable_blend = true);
            Simp.immediate_quad(board_origin.x, board_origin.y, board_end.x, board_end.y, .{0, 0, 0, .6});

            // Center the whole menu, title included, on the board.
            menu := MENUS[cast(int) state];
            title_height := cell_size * 3;
            item_height  := cell_size * 1.5;
            x := board_origin.x + board_size / 2;
            y := board_origin.y + (board_size - title_height - item_height * menu.items.count) / 2;

            draw_text(menu.title, x, y + title_height / 2, .5, TITLE_SIZE, TEXT_COLOR);
            y += title_height;

            for menu.items {
                color := ifx it_index == menu_selected then SELECTED_COLOR else DIM_TEXT_COLOR;
                draw_text(it, x, y + item_height / 2, .5, TEXT_SIZE, color);
                y += item_height;
            }
        }

        Simp.swap_buffers(my_window);
        reset_temporary_storage();

        //
        // Wait for the next frame
        //
        target_fps: float64 = 240;
        #if OS == .MACOS {
            // The window can move between displays, so look this up every frame.
            get_object :: #type (*void, ObjC.Selector) -> *void #c_call;
            get_int    :: #type (*void, ObjC.Selector) -> s64 #c_call;

            target_fps = 60;
            screen := (cast(get_object) ObjC.objc_msgSend)(my_window, ObjC.selector("screen"));
            if screen { // Null when the window is off screen.
                fps := (cast(get_int) ObjC.objc_msgSend)(screen, ObjC.selector("maximumFramesPerSecond")); // Needs macOS 12.
                if fps > 0  target_fps = xx fps;
            }
        }
        next_frame_time = max(next_frame_time + 1 / target_fps, seconds_since_init()); // Don't try to catch up after a slow frame.

        // Sleeping isn't precise, so stop a little early and spin for the rest.
        SPIN_TIME :: 0.002;
        while next_frame_time - seconds_since_init() > SPIN_TIME  sleep_milliseconds(1);
        while seconds_since_init() < next_frame_time {}
    }
}

// Moves the food to a random free cell. Expects that there is one.
place_food :: () {
    while true {
        food_pos = .{xx (random_get() % GRID_WIDTH), xx (random_get() % GRID_WIDTH)};

        on_snake := false;
        for 0..snake_count-1  if snake[it] == food_pos  on_snake = true;
        if !on_snake  return;
    }
}

// Draws a sprite in a cell, rotated to face direction. It covers the cell between from and to, measured along direction:
// 0 to 1 is the whole cell, and -0.5 to 0.5 is a sprite that is halfway into the cell.
draw_sprite :: (texture: *Simp.Texture, cell: Vector2, direction: Vector2, from := 0.0, to := 1.0, color := SNAKE_COLOR) {
    center := board_origin + (cell + Vector2.{.5, .5}) * cell_size;
    back   := center + direction * ((from - .5) * cell_size);
    front  := center + direction * ((to   - .5) * cell_size);
    side   := Vector2.{-direction.y, direction.x} * (cell_size / 2);

    // Facing left is a 180 degree rotation, which would turn the head upside down, so mirror the texture.
    top, bottom := 0.0, 1.0;
    if direction.x < 0  top, bottom = 1.0, 0.0;

    Simp.set_shader_for_images(texture);
    Simp.immediate_quad(back - side, front - side, front + side, back + side, color, .{0, top}, .{1, top}, .{1, bottom}, .{0, bottom});

    // A sprite entering through an edge is still partly on the opposite side. Anywhere else, this copy is outside the board and hidden.
    if from < 0 {
        wrap := direction * board_size;
        Simp.immediate_quad(back - side + wrap, front - side + wrap, front + side + wrap, back + side + wrap, color, .{0, top}, .{1, top}, .{1, bottom}, .{0, bottom});
    }
}

// Draws text centered vertically on center_y. For align, 0 puts the left edge at x, 0.5 the center, and 1 the right edge.
draw_text :: (text: string, x: float, center_y: float, align: float, size_in_cells: float, color: Vector4) {
    // Simp caches fonts by size, so this only loads when the size changes.
    font := Simp.get_font_at_size("font", "font.ttf", max(cast(int) (cell_size * size_in_cells), 1));
    assert(font != null);

    left := x - Simp.prepare_text(font, text) * align;
    baseline := center_y + font.typical_ascender / 2.0; // Simp positions text by the bottom of its capital letters.
    Simp.draw_prepared_text(font, cast(int) left, cast(int) baseline, color);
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
