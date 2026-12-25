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
CANVAS_SIZE      :: GRID_WIDTH * 32; // Initial window size.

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
game_over: bool;
game_won: bool;
pause: bool;
TICK_RATE : float64 : 0.09; // Seconds between moves.
tick_timer: float64 = TICK_RATE;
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

    my_window = create_window(CANVAS_SIZE, CANVAS_SIZE, "Snake");
    Simp.set_render_target(my_window, .LEFT_HANDED);
    update_layout();

    data_folder = join(path_strip_filename(get_path_of_running_executable()), "textures");
    print("data_folder is '%'\n", data_folder);

    textures: Textures;
    init_textures(*textures);
    my_init_fonts();
    random_seed(current_time_consensus().low);
    init_game();

    last_time := seconds_since_init();
    quit := false;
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

            if it.type == {
                case .KEYBOARD;
                if it.key_pressed && it.key_code == .ESCAPE                                     quit = true;
                if it.key_pressed && it.key_code == .ARROW_UP && move_direction != .{0, 1}      next_direction = .{0, -1};
                if it.key_pressed && it.key_code == .ARROW_DOWN && move_direction != .{0, -1}   next_direction = .{0, 1};
                if it.key_pressed && it.key_code == .ARROW_LEFT && move_direction != .{1, 0}    next_direction = .{-1, 0};
                if it.key_pressed && it.key_code == .ARROW_RIGHT && move_direction != .{-1, 0}  next_direction = .{1, 0};
                if it.key_pressed && it.key_code == .ENTER && game_over                         init_game();
                if it.key_pressed && it.key_code == .F1                                         pause = !pause;
            }
        }

        now := seconds_since_init();
        dt  := now - last_time;
        last_time = now;

        if !pause && !game_over  update_game(dt);
        draw_game(*textures);
        sleep_milliseconds(5);
        reset_temporary_storage();
    }
}

// Fit the largest possible square board into the window and center it.
update_layout :: () {
    width, height := Simp.get_render_dimensions(my_window);

    // Whole-pixel cells, so there are no seams between segments.
    cell_pixels := max(min(width, height) / GRID_WIDTH, 1);
    board_pixels := cell_pixels * GRID_WIDTH;

    cell_size    = xx cell_pixels;
    board_size   = xx board_pixels;
    board_origin = .{xx ((width - board_pixels) / 2), xx ((height - board_pixels) / 2)};
}

update_game :: (dt: float64) {
    // Clamp dt so a long stall doesn't cause a burst of moves afterwards.
    tick_timer -= min(dt, TICK_RATE);
    if tick_timer > 0  return;
    tick_timer += TICK_RATE;

    move_snake();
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

    for 1..snake_count-1 {
        if snake[it] == head_pos {
            game_over = true;
            return;
        }
    }

    if head_pos == food_pos {
        snake[snake_count] = next_part_pos;
        snake_count += 1;

        if snake_count == MAX_SNAKE_LENGTH {
            game_won  = true;
            game_over = true;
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

    draw_snake(*textures.head_map, *textures.body_map, *textures.tail_map, move_direction);
    if !game_won   draw_food(*textures.food_map);
    if game_over   game_over_text();

    Simp.swap_buffers(my_window, vsync=true);
}

draw_snake :: (head: *Texture, body: *Texture, tail: *Texture, move_direction: Vector2) {
    for 0..snake_count-1 {
        half   := cell_size / 2;
        center := board_origin + snake[it] * cell_size + Vector2.{half, half};

        dir := ifx it == 0 then move_direction else wrap_direction(snake[it], snake[it-1]);
        rot := atan2( xx dir.y, xx dir.x);

        p0 := Vector2.{-half, -half};
        p1 := Vector2.{half, -half};
        p2 := Vector2.{half, half};
        p3 := Vector2.{-half, half};

        rp0 := rotate(p0, rot) + center;
        rp1 := rotate(p1, rot) + center;
        rp2 := rotate(p2, rot) + center;
        rp3 := rotate(p3, rot) + center;

        if it == 0 {
            Simp.set_shader_for_images(head);
        } else if it == snake_count-1 {
            Simp.set_shader_for_images(tail);
        } else {
            Simp.set_shader_for_images(body);
        }
        Simp.immediate_quad(rp0, rp1, rp2, rp3, .{.50, .50, .50, 1});
    }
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

game_over_text :: () {
    // Simp caches fonts by size, so this only loads when the size changes.
    font := get_font();

    x       := cast(int) (board_origin.x + board_size / 4);
    y       := cast(int) (board_origin.y + board_size / 4);
    y_lower := cast(int) (board_origin.y + board_size / 2);

    Simp.draw_text(font, x, y, ifx game_won then "You won!" else "Game Over!");
    Simp.draw_text(font, x, y_lower, "Press [ENTER] to start again!");
}

get_font :: () -> *Simp.Dynamic_Font {
    pixel_height := max(cast(int) board_size / 24, 1);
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
    get_font(); // Load it now, so a missing font fails at startup.
}

init_game :: () {
    snake_head_pos = .{GRID_WIDTH/3, GRID_WIDTH/3};
    snake[0] = snake_head_pos;
    snake[1] = snake_head_pos - .{0, 1};
    snake[2] = snake_head_pos - .{0, 2};
    snake_count = 3;
    move_direction = .{0, 1};
    next_direction = move_direction;
    tick_timer = TICK_RATE;
    pause = false;
    game_over = false;
    game_won = false;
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


#import "Window_Creation";
#import "Basic";
#import "Math";
#import "System";
#import "String";
#import "Random";

Simp  :: #import "Simp";
Input :: #import "Input";
