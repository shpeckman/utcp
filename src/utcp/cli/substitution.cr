# :nodoc:
#
# Replaces placeholders in a Bash command by references to variables, quoted to fit their
# place, so that each stays a single value.
#
# Follows quotes and nested commands, but is no full parser: where the place is unclear, or
# Bash would evaluate the value, it raises `ConfigurationError`.
class UTCP::CLI::Substitution
  private PLACEHOLDER = /UTCP_ARG_([a-zA-Z0-9_]+?)_UTCP_END/

  private enum Context
    Double
    # `$(…)`, `<(…)` or `(…)`, with quotes of their own.
    Command
    Arithmetic
    Backticks
  end

  @contexts = [] of Context
  @position = 0
  # Why placeholders from here on are refused.
  @obstacle : String?

  # The block returns the variable that holds the argument with the given name.
  def self.apply(command : String, &variable : String -> String) : String
    new(command, variable).apply
  end

  private def initialize(@command : String, @variable : String -> String)
    @io = String::Builder.new
  end

  def apply : String
    while byte = peek
      if @contexts.last? == Context::Double
        double(byte)
      else
        plain(byte)
      end
    end
    @io.to_s
  end

  private def double(byte : UInt8) : Nil
    case byte
    when 'U'.ord  then placeholder { |name| "${#{name}}" }
    when '\\'.ord then copy(2)
    when '"'.ord  then leave
    when '$'.ord  then expansion
    when '`'.ord  then backtick
    else               copy
    end
  end

  private def plain(byte : UInt8) : Nil
    case byte
    when 'U'.ord  then placeholder { |name| %("$#{name}") }
    when '\\'.ord then copy(2)
    when '\''.ord then single
    when '"'.ord  then enter(Context::Double)
    when '$'.ord  then expansion
    when '`'.ord  then backtick
    when '('.ord
      peek(1) === '(' ? enter(Context::Arithmetic, 2) : enter(@contexts.last? == Context::Arithmetic ? Context::Arithmetic : Context::Command)
    when ')'.ord then @contexts.empty? ? copy : close
    when '#'.ord then word_start? ? comment : copy
    when '<'.ord then redirection
    when 'c'.ord
      # The patterns of `case` hold unpaired parentheses.
      @obstacle ||= "after case in a nested command" if nested_case?
      copy
    else copy
    end
  end

  private def expansion : Nil
    if peek(1) === '(' && peek(2) === '('
      enter(Context::Arithmetic, 3)
    elsif peek(1) === '('
      enter(Context::Command, 2)
    elsif peek(1) === '[' && @contexts.last? != Context::Arithmetic
      @obstacle ||= "after $[…]"
      copy(2)
    elsif peek(1) === '\'' && @contexts.last? != Context::Double
      ansi
    else
      copy
    end
  end

  # Arithmetic is entered with both parentheses, but may hold single ones.
  private def close : Nil
    if @contexts.last? == Context::Arithmetic && peek(1) === ')' && !nested_arithmetic?
      leave(2)
    elsif @contexts.last?.in?(Context::Arithmetic, Context::Command)
      leave
    else
      copy
    end
  end

  private def nested_arithmetic? : Bool
    @contexts.size > 1 && @contexts[-2] == Context::Arithmetic
  end

  private def backtick : Nil
    if index = @contexts.rindex(Context::Backticks)
      @contexts.truncate(0, index)
      copy
    else
      enter(Context::Backticks)
    end
  end

  # Nothing but the closing quote is special here.
  private def single : Nil
    copy
    while byte = peek
      case byte
      when '\''.ord then return copy
      when 'U'.ord  then placeholder { |name| %('"$#{name}"') }
      else               copy
      end
    end
  end

  private def ansi : Nil
    copy(2)
    while byte = peek
      case byte
      when '\''.ord then return copy
      when '\\'.ord then copy(2)
      when 'U'.ord  then placeholder { |_| refuse("inside $'…'") }
      else               copy
      end
    end
  end

  private def comment : Nil
    while (byte = peek) && byte != '\n'.ord
      copy
    end
  end

  private def redirection : Nil
    count = 1
    while peek(count) === '<'
      count += 1
    end
    @obstacle ||= "after a here-document" if count == 2 && @contexts.last? != Context::Arithmetic
    copy(count)
  end

  private def word_start? : Bool
    return true if @position == 0
    @command.byte_at(@position - 1).unsafe_chr.in?(' ', '\t', '\n', ';', '&', '|', '(', ')')
  end

  private def nested_case? : Bool
    return false if @contexts.empty? || !word_start?
    @command.byte_slice(@position, 4) == "case" && peek(4).try(&.unsafe_chr.ascii_whitespace?) == true
  end

  private def placeholder(& : String -> String) : Nil
    match = PLACEHOLDER.match_at_byte_index(@command, @position, Regex::MatchOptions::ANCHORED)
    return copy unless match
    refuse(@obstacle) if @obstacle
    refuse("inside backticks; use $(…)") if @contexts.includes?(Context::Backticks)
    # Bash would run commands that the value contains.
    refuse("inside arithmetic") if @contexts.includes?(Context::Arithmetic)
    @io << yield @variable.call(match[1])
    @position = match.byte_end(0)
  end

  private def refuse(place : String?) : NoReturn
    raise ConfigurationError.new("Arguments cannot be used #{place} in a command")
  end

  private def enter(context : Context, count : Int32 = 1) : Nil
    @contexts << context
    copy(count)
  end

  private def leave(count : Int32 = 1) : Nil
    @contexts.pop
    copy(count)
  end

  private def peek(offset : Int32 = 0) : UInt8?
    @command.to_slice[@position + offset]?
  end

  private def copy(count : Int32 = 1) : Nil
    count = Math.min(count, @command.bytesize - @position)
    @io.write(@command.to_slice[@position, count])
    @position += count
  end
end
