# frozen_string_literal: true
#--
# ERB::Compiler
#
# Compiles ERB templates into Ruby code; the compiled code produces the
# template result when evaluated. ERB::Compiler provides hooks to define how
# generated output is handled.
#
# Internally ERB does something like this to generate the code returned by
# ERB#src:
#
#   compiler = ERB::Compiler.new('<>')
#   compiler.pre_cmd    = ["_erbout=+''"]
#   compiler.put_cmd    = "_erbout.<<"
#   compiler.insert_cmd = "_erbout.<<"
#   compiler.post_cmd   = ["_erbout"]
#
#   code, enc = compiler.compile("Got <%= obj %>!\n")
#   puts code
#
# <i>Generates</i>:
#
#   #coding:UTF-8
#   _erbout=+''; _erbout.<< "Got ".freeze; _erbout.<<(( obj ).to_s); _erbout.<< "!\n".freeze; _erbout
#
# By default the output is sent to the print method.  For example:
#
#   compiler = ERB::Compiler.new('<>')
#   code, enc = compiler.compile("Got <%= obj %>!\n")
#   puts code
#
# <i>Generates</i>:
#
#   #coding:UTF-8
#   print "Got ".freeze; print(( obj ).to_s); print "!\n".freeze
#
# == Evaluation
#
# The compiled code can be used in any context where the names in the code
# correctly resolve. Using the last example, each of these print 'Got It!'
#
# Evaluate using a variable:
#
#   obj = 'It'
#   eval code
#
# Evaluate using an input:
#
#   mod = Module.new
#   mod.module_eval %{
#     def get(obj)
#       #{code}
#     end
#   }
#   extend mod
#   get('It')
#
# Evaluate using an accessor:
#
#   klass = Class.new Object
#   klass.class_eval %{
#     attr_accessor :obj
#     def initialize(obj)
#       @obj = obj
#     end
#     def get_it
#       #{code}
#     end
#   }
#   klass.new('It').get_it
#
# Good! See also ERB#def_method, ERB#def_module, and ERB#def_class.
class ERB::Compiler # :nodoc:
  class PercentLine # :nodoc:
    def initialize(str)
      @value = str
    end
    attr_reader :value
    alias :to_s :value
  end

  class Scanner # :nodoc:
    @scanner_map = {}.freeze

    class << self
      def register_scanner(klass, trim_mode, percent)
        @scanner_map = @scanner_map.merge([trim_mode, percent].freeze => klass).freeze
      end
      alias :regist_scanner :register_scanner
    end

    def self.default_scanner=(klass)
      @default_scanner = klass
    end

    def self.make_scanner(src, trim_mode, percent)
      klass = @scanner_map.fetch([trim_mode, percent], @default_scanner)
      klass.new(src, trim_mode, percent)
    end

    DEFAULT_STAGS = %w(<%% <%= <%# <%).freeze
    DEFAULT_ETAGS = %w(%%> %>).freeze
    def initialize(src, trim_mode, percent)
      @src = src
      @stag = nil
      @stags = DEFAULT_STAGS
      @etags = DEFAULT_ETAGS
    end
    attr_accessor :stag
    attr_reader :stags, :etags

    def scan; end
  end

  class TrimScanner < Scanner # :nodoc:
    def initialize(src, trim_mode, percent)
      super
      @trim_mode = trim_mode
      @percent = percent
      if @trim_mode == '>'
        @scan_reg  = /(.*?)(%>\r?\n|#{(stags + etags).join('|')}|\n|\z)/m
        @scan_line = self.method(:trim_line1)
      elsif @trim_mode == '<>'
        @scan_reg  = /(.*?)(%>\r?\n|#{(stags + etags).join('|')}|\n|\z)/m
        @scan_line = self.method(:trim_line2)
      elsif @trim_mode == '-'
        @scan_reg  = /(.*?)(^[ \t]*<%\-|<%\-|-%>\r?\n|-%>|#{(stags + etags).join('|')}|\z)/m
        @scan_line = self.method(:explicit_trim_line)
      else
        @scan_reg  = /(.*?)(#{(stags + etags).join('|')}|\n|\z)/m
        @scan_line = self.method(:scan_line)
      end
    end

    def scan(&block)
      @stag = nil
      if @percent
        @src.each_line do |line|
          percent_line(line, &block)
        end
      else
        @scan_line.call(@src, &block)
      end
      nil
    end

    def percent_line(line, &block)
      if @stag || line[0] != ?%
        return @scan_line.call(line, &block)
      end

      line[0] = ''
      if line[0] == ?%
        @scan_line.call(line, &block)
      else
        yield(PercentLine.new(line.chomp))
      end
    end

    def scan_line(line)
      line.scan(@scan_reg) do |tokens|
        tokens.each do |token|
          next if token.empty?
          yield(token)
        end
      end
    end

    def trim_line1(line)
      line.scan(@scan_reg) do |tokens|
        tokens.each do |token|
          next if token.empty?
          if token == "%>\n" || token == "%>\r\n"
            yield('%>')
            yield(:cr)
          else
            yield(token)
          end
        end
      end
    end

    def trim_line2(line)
      head = nil
      line.scan(@scan_reg) do |tokens|
        tokens.each do |token|
          next if token.empty?
          head = token unless head
          if token == "%>\n" || token == "%>\r\n"
            yield('%>')
            if is_erb_stag?(head)
              yield(:cr)
            else
              yield("\n")
            end
            head = nil
          else
            yield(token)
            head = nil if token == "\n"
          end
        end
      end
    end

    def explicit_trim_line(line)
      line.scan(@scan_reg) do |tokens|
        tokens.each do |token|
          next if token.empty?
          if @stag.nil? && /[ \t]*<%-/ =~ token
            yield('<%')
          elsif @stag && (token == "-%>\n" || token == "-%>\r\n")
            yield('%>')
            yield(:cr)
          elsif @stag && token == '-%>'
            yield('%>')
          else
            yield(token)
          end
        end
      end
    end

    ERB_STAG = %w(<%= <%# <%).freeze
    def is_erb_stag?(s)
      ERB_STAG.member?(s)
    end
  end

  Scanner.default_scanner = TrimScanner

  # Loaded up front, not when first needed, so that compiling in a Ractor
  # never calls require. Only scanners with custom tags use it.
  begin
    require 'strscan'
  rescue LoadError
  end

  # SimpleScanner and ExplicitScanner find tags by searching for the bytes
  # "<%" and "%>", then looking at the byte on either side. The compiler
  # scans a binary (String#b) copy of the template, so byte offsets are
  # character offsets and every tag is plain ASCII.
  module ByteScanning # :nodoc:
    PERCENT = '%'.ord
    DASH    = '-'.ord
    SPACE   = ' '.ord
    TAB     = "\t".ord
    CR      = "\r".ord
    LF      = "\n".ord

    # The byte after "<%" picks the start tag; anything else means plain "<%".
    STAG_AFTER = { PERCENT => '<%%', '='.ord => '<%=', '#'.ord => '<%#' }.freeze

    private

    def default_tags?
      stags == Scanner::DEFAULT_STAGS && etags == Scanner::DEFAULT_ETAGS
    end
  end

  class SimpleScanner < Scanner # :nodoc:
    include ByteScanning

    def scan(&block)
      return scan_with_regexp(&block) unless default_tags?

      pos = 0
      while pos < @src.bytesize
        if @stag
          # Inside a tag: find "%>", or "%%>" (a literal "%>").
          tag_start = @src.byteindex('%>', pos) or break
          if tag_start > pos && @src.getbyte(tag_start - 1) == PERCENT
            tag_start -= 1
            tag = '%%>'
          else
            tag = '%>'
          end
        else
          # Outside a tag: find "<%", "<%%", "<%=" or "<%#".
          tag_start = @src.byteindex('<%', pos) or break
          tag = STAG_AFTER.fetch(@src.getbyte(tag_start + 2), '<%')
        end

        yield @src.byteslice(pos, tag_start - pos) if tag_start > pos
        yield tag
        pos = tag_start + tag.bytesize
      end
      yield @src.byteslice(pos, @src.bytesize - pos) if pos < @src.bytesize
    end

    private

    # Used only when a subclass overrides #stags or #etags.
    def scan_with_regexp
      stag_reg = /(.*?)(#{stags.join('|')}|\z)/m
      etag_reg = /(.*?)(#{etags.join('|')}|\z)/m
      scanner = StringScanner.new(@src)
      while ! scanner.eos?
        scanner.scan(@stag ? etag_reg : stag_reg)
        yield(scanner[1])
        yield(scanner[2])
      end
    end
  end
  Scanner.register_scanner(SimpleScanner, nil, false)

  # trim_mode: '-'. Adds "<%-", which also drops the indentation before it
  # when it starts a line, and "-%>", which also drops the newline after it.
  class ExplicitScanner < Scanner # :nodoc:
    include ByteScanning

    def scan(&block)
      return scan_with_regexp(&block) unless default_tags?

      pos = 0
      while pos < @src.bytesize
        if @stag
          # Inside a tag: find "%>", "%%>" (a literal "%>") or "-%>".
          tag_start = @src.byteindex('%>', pos) or break
          tag_end = tag_start + 2
          case tag_start > pos && @src.getbyte(tag_start - 1)
          when PERCENT then tag_start -= 1; tag = '%%>'
          when DASH    then tag_start -= 1; tag = '-%>'
          else              tag = '%>'
          end
        else
          # Outside a tag: find "<%", "<%%", "<%=", "<%#" or "<%-".
          tag_start = @src.byteindex('<%', pos) or break
          if @src.getbyte(tag_start + 2) == DASH
            tag = '<%-'
            tag_end = tag_start + 3
            tag_start = indentation_start(tag_start, pos)
          else
            tag = STAG_AFTER.fetch(@src.getbyte(tag_start + 2), '<%')
            tag_end = tag_start + tag.bytesize
          end
        end

        yield @src.byteslice(pos, tag_start - pos) if tag_start > pos
        pos = tag_end
        case tag
        when '<%-'
          yield '<%'
        when '-%>'
          yield '%>'
          if (newline = newline_size(pos))
            yield :cr
            pos += newline
          end
        else
          yield tag
        end
      end
      yield @src.byteslice(pos, @src.bytesize - pos) if pos < @src.bytesize
    end

    private

    # Where the text before a "<%-" at +tag_start+ ends: before the spaces
    # and tabs leading up to it if they start a line, otherwise at the tag.
    # +pos+ counts as a line start, as ^ does in StringScanner, so
    # "<% a %>  <%- b %>" drops those two spaces too.
    def indentation_start(tag_start, pos)
      i = tag_start
      i -= 1 while i > pos && (@src.getbyte(i - 1) == SPACE || @src.getbyte(i - 1) == TAB)
      i == pos || @src.getbyte(i - 1) == LF ? i : tag_start
    end

    # Size of the "\n" or "\r\n" at +pos+, 0 at the end of the template,
    # nil if anything else follows.
    def newline_size(pos)
      if @src.getbyte(pos) == LF
        1
      elsif @src.getbyte(pos) == CR && @src.getbyte(pos + 1) == LF
        2
      elsif pos == @src.bytesize
        0
      end
    end

    # Used only when a subclass overrides #stags or #etags.
    def scan_with_regexp
      stag_reg = /(.*?)(^[ \t]*<%-|<%-|#{stags.join('|')}|\z)/m
      etag_reg = /(.*?)(-%>|#{etags.join('|')}|\z)/m
      scanner = StringScanner.new(@src)
      while ! scanner.eos?
        scanner.scan(@stag ? etag_reg : stag_reg)
        yield(scanner[1])

        elem = scanner[2]
        if /[ \t]*<%-/ =~ elem
          yield('<%')
        elsif elem == '-%>'
          yield('%>')
          yield(:cr) if scanner.scan(/(\r?\n|\z)/)
        else
          yield(elem)
        end
      end
    end
  end
  Scanner.register_scanner(ExplicitScanner, '-', false)

  class Buffer # :nodoc:
    def initialize(compiler, enc=nil, frozen=nil)
      @compiler = compiler
      @line = []
      @script = +''
      @script << "#coding:#{enc}\n" if enc
      @script << "#frozen-string-literal:#{frozen}\n" unless frozen.nil?
      @compiler.pre_cmd.each do |x|
        push(x)
      end
    end
    attr_reader :script

    def push(cmd)
      @line << cmd
    end

    def cr
      @script << (@line.join('; '))
      @line = []
      @script << "\n"
    end

    def close
      return unless @line
      @compiler.post_cmd.each do |x|
        push(x)
      end
      @script << (@line.join('; '))
      @line = nil
    end
  end

  def add_put_cmd(out, content)
    out.push("#{@put_cmd} #{content.dump}.freeze#{"\n" * content.count("\n")}")
  end

  def add_insert_cmd(out, content)
    out.push("#{@insert_cmd}((#{content}).to_s)")
  end

  # Compiles an ERB template into Ruby code.  Returns an array of the code
  # and encoding like ["code", Encoding].
  def compile(s)
    enc = s.encoding
    raise ArgumentError, "#{enc} is not ASCII compatible" if enc.dummy?
    s = s.b # see String#b
    magic_comment = detect_magic_comment(s, enc)
    out = Buffer.new(self, *magic_comment)

    self.content = +''
    scanner = make_scanner(s)
    scanner.scan do |token|
      next if token.nil?
      next if token == ''
      if scanner.stag.nil?
        compile_stag(token, out, scanner)
      else
        compile_etag(token, out, scanner)
      end
    end
    add_put_cmd(out, content) if content.size > 0
    out.close
    return out.script, *magic_comment
  end

  def compile_stag(stag, out, scanner)
    case stag
    when PercentLine
      add_put_cmd(out, content) if content.size > 0
      self.content = +''
      out.push(stag.to_s)
      out.cr
    when :cr
      out.cr
    when '<%', '<%=', '<%#'
      scanner.stag = stag
      add_put_cmd(out, content) if content.size > 0
      self.content = +''
    when "\n"
      content << "\n"
      add_put_cmd(out, content)
      self.content = +''
    when '<%%'
      content << '<%'
    else
      content << stag
    end
  end

  def compile_etag(etag, out, scanner)
    case etag
    when '%>'
      compile_content(scanner.stag, out)
      scanner.stag = nil
      self.content = +''
    when '%%>'
      content << '%>'
    else
      content << etag
    end
  end

  def compile_content(stag, out)
    case stag
    when '<%'
      if content[-1] == ?\n
        content.chop!
        out.push(content)
        out.cr
      else
        out.push(content)
      end
    when '<%='
      add_insert_cmd(out, content)
    when '<%#'
      out.push("\n" * content.count("\n")) # only adjust lineno
    end
  end

  def prepare_trim_mode(mode) # :nodoc:
    case mode
    when 1
      return [false, '>']
    when 2
      return [false, '<>']
    when 0, nil
      return [false, nil]
    when String
      unless mode.match?(/\A(%|-|>|<>){1,2}\z/)
        warn_invalid_trim_mode(mode, uplevel: 5)
      end

      perc = mode.include?('%')
      if mode.include?('-')
        return [perc, '-']
      elsif mode.include?('<>')
        return [perc, '<>']
      elsif mode.include?('>')
        return [perc, '>']
      else
        [perc, nil]
      end
    else
      warn_invalid_trim_mode(mode, uplevel: 5)
      return [false, nil]
    end
  end

  def make_scanner(src) # :nodoc:
    Scanner.make_scanner(src, @trim_mode, @percent)
  end

  # Construct a new compiler using the trim_mode. See ERB::new for available
  # trim modes.
  def initialize(trim_mode)
    @percent, @trim_mode = prepare_trim_mode(trim_mode)
    @put_cmd = 'print'
    @insert_cmd = @put_cmd
    @pre_cmd = []
    @post_cmd = []
  end
  attr_reader :percent, :trim_mode

  # The command to handle text that ends with a newline
  attr_accessor :put_cmd

  # The command to handle text that is inserted prior to a newline
  attr_accessor :insert_cmd

  # An array of commands prepended to compiled code
  attr_accessor :pre_cmd

  # An array of commands appended to compiled code
  attr_accessor :post_cmd

  private

  # A buffered text in #compile
  attr_accessor :content

  def detect_magic_comment(s, enc = nil)
    re = @percent ? /\G(?:<%#(.*?)%>|%#(.*)\n)/ : /\G<%#(.*?)%>/
    frozen = nil
    s.scan(re) do
      comment = $+
      comment = $1 if comment[/-\*-\s*([^\s].*?)\s*-\*-$/]
      case comment
      when %r"coding\s*[=:]\s*([[:alnum:]\-_]+)"
        enc = Encoding.find($1.sub(/-(?:mac|dos|unix)/i, ''))
      when %r"frozen[-_]string[-_]literal\s*:\s*([[:alnum:]]+)"
        frozen = $1
      end
    end
    return enc, frozen
  end

  # :stopdoc:
  WARNING_UPLEVEL = Class.new {
    attr_reader :c
    def initialize from
      @c = caller.length - from.length
    end
  }.new(caller(0)).c
  private_constant :WARNING_UPLEVEL

  def warn_invalid_trim_mode(mode, uplevel:)
    warn "Invalid ERB trim mode: #{mode.inspect} (trim_mode: nil, 0, 1, 2, or String composed of '%' and/or '-', '>', '<>')", uplevel: uplevel + WARNING_UPLEVEL
  end
end
