# frozen_string_literal: true

module EcoflowDashboard
  # Whether a station runs from the grid or from its own battery, decided from the values the
  # station itself sent over MQTT (never from the cloud snapshot, which lags by minutes).
  #
  # Signals seen in real captures, by station type:
  #
  #                                       outage, cable in    cable pulled out   on grid
  #   with AC input sensing  inv.acInVol   ~100 V (floats)     last mains value   ~207–253 V
  #                          inv.acInFreq  random (e.g. 38 Hz) last mains value   50 Hz
  #                          inputWatts    0                   0                  0 once full, > 0 charging
  #                          dsgRemainTime counting down       counting down      5999
  #   without AC input sensing inputWatts  0                   0                  0 once full, = load passed through
  #                          dsgRemainTime counting down       counting down      5999
  #
  # With the cable pulled out a station may keep reporting the last mains reading, even in its full
  # report and in the cloud: a mains voltage proves nothing, only one off the mains does.
  # So the first rule that answers wins:
  #   1. Power coming in on the AC input: grid (charging, or the load passed through).
  #   2. AC input voltage below MIN_GRID_VOLTS or at a non-mains frequency, where the station reports it:
  #      battery. Without the grid a plugged-in input floats around 100 V at a random frequency.
  #   3. The battery discharge timer: 5999 means "not discharging", which on a station plugged into
  #      the wall means the grid carries it; any other value is the battery running down.
  #   4. Nothing of the above sent yet: unknown (nil).
  #
  # Only values sent within FRESH_FOR count. A station sends most values only when they change, and
  # some (DELTA 2 Max) stop sending input power altogether when nobody asks: an outage at 16:05 left
  # inputWatts at the 487 W of its last charge until 17:38, and rule 1 kept saying grid all along.
  #
  # Not used, because they don't follow the power source on every model:
  #   bms_bmsStatus.outputWatts — can stay 0 while the battery feeds the load
  #   pd.wattsInSum             — may include the inverter's input from the battery, or be missing
  module PowerMode
    VOLTS_KEY = 'inv.acInVol'           # mV
    FREQ_KEY  = 'inv.acInFreq'          # Hz
    AC_IN_KEY = 'inv.inputWatts'        # W, power on the AC input
    TIMER_KEY = 'bms_emsStatus.dsgRemainTime' # min until the battery is empty
    KEYS = [VOLTS_KEY, FREQ_KEY, AC_IN_KEY, TIMER_KEY].freeze

    NOT_RUNNING    = 5999   # a timer's value while it isn't counting down
    MIN_GRID_VOLTS = 180    # between the ~100 V an idle input floats at and the 207–253 V mains range
    MAINS_HZ       = 45..65
    MIN_AC_WATTS   = 5
    FRESH_FOR      = 10 * 60 # s: two full reports (every 5 min) and a margin

    module_function

    # A station timer in minutes, nil when it isn't counting down (0, NOT_RUNNING, missing)
    def timer_minutes(value)
      minutes = value&.to_i
      minutes if minutes&.between?(1, NOT_RUNNING - 1)
    end

    # live: { quota key => value } sent by the station; ages: { quota key => s since it came }, nil when
    # all are fresh. Returns :grid, :battery or nil.
    def detect(live, ages = nil)
      live = live.select { |key, _| ages.fetch(key, 0) <= FRESH_FOR } if ages
      return :grid if live[AC_IN_KEY].to_f >= MIN_AC_WATTS
      return :battery if off_mains?(live)

      timer = live[TIMER_KEY]
      return if timer.nil?

      timer.to_i >= NOT_RUNNING ? :grid : :battery
    end

    # The AC input reads like no mains: a floating voltage or a frequency out of the mains range
    def off_mains?(live)
      return false unless live.key?(VOLTS_KEY)

      hertz = live[FREQ_KEY]
      live[VOLTS_KEY].to_f / 1000 < MIN_GRID_VOLTS || (!hertz.nil? && !MAINS_HZ.cover?(hertz.to_f))
    end
  end
end
