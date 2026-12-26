OUTPUT_EXECUTABLE_NAME := "snake";

#run {
    set_build_options_dc(.{do_output = false});

    args := get_build_options().compile_time_command_line;

    target_x64     := array_find(args, "-x64");
    target_arm     := array_find(args, "-arm64");

    cpu_target := CPU;
    os_target  := OS;
    if target_x64  cpu_target = .X64;
    if target_arm  cpu_target = .ARM64;

    // Works as "jai first.jai -optimized", which the compiler applies to our own options, or "jai first.jai - -optimized".
    optimized := array_find(args, "-optimized") || get_build_options().array_bounds_check == .OFF;

    log("Compiling for % % (%)", os_target, cpu_target, ifx optimized then "optimized" else "debug");

    android_main_directory: string;
    build_output_directory := "";

    w := compiler_create_workspace("Target workspace");
    options := get_build_options(w);
    copy_commonly_propagated_fields(get_build_options(), *options);
    options.cpu_target = cpu_target;
    options.os_target  = os_target;
    options.output_executable_name = OUTPUT_EXECUTABLE_NAME;
    set_optimization(*options, ifx optimized then Optimization_Type.VERY_OPTIMIZED else .DEBUG);
    if optimized  options.backend = .LLVM; // The x64 backend doesn't optimize.
    options.stack_trace = !optimized;
    if cpu_target == .ARM64 {
        options.backend = .LLVM;
        options.llvm_options.target_system_features = "+lse";
    }

    options.output_path = build_output_directory;

    set_build_options(options, w);

    compiler_begin_intercept(w);
    add_build_string(ifx optimized then "DEBUG :: false;" else "DEBUG :: true;", w); // Used by the game to choose where logs go.
    add_build_file("source/snake.jai", w);

    while true {
        message := compiler_wait_for_message();
        if message.kind == {
            case .PHASE;
                phase_message := cast(*Message_Phase) message;

            case .ERROR;
                exit(1);

            case .COMPLETE;
                break;
        }
    }
    compiler_end_intercept(w);
};

#import "Basic";
#import "Compiler";
#import "File";
#import "File_Utilities";
#import "String";
